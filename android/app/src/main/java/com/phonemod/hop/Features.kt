package com.phonemod.hop

import android.Manifest
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.telephony.SmsManager
import org.json.JSONObject

/**
 * What's playing on the phone, for Hop's menu on the Mac (and the Mac's media keys), and play/pause/skip from the Mac.
 * Android lets a notification listener see other apps' media sessions, so this rides on [OtpListener]'s access.
 */
object MediaBridge {
    private val handler = Handler(Looper.getMainLooper())
    private var manager: MediaSessionManager? = null
    private var component: ComponentName? = null
    private var controller: MediaController? = null
    private var app: Context? = null
    @Volatile private var last = ""

    private val sessionsListener = MediaSessionManager.OnActiveSessionsChangedListener { list -> pick(list.orEmpty()) }

    private val callback = object : MediaController.Callback() {
        override fun onPlaybackStateChanged(state: PlaybackState?) = report(false)
        override fun onMetadataChanged(metadata: MediaMetadata?) = report(false)
        override fun onSessionDestroyed() { refresh() }
    }

    /** Called when the notification listener connects. */
    fun start(listener: NotificationListenerService) {
        handler.post {
            app = listener.applicationContext
            val m = listener.getSystemService(MediaSessionManager::class.java) ?: return@post
            val cn = ComponentName(listener, OtpListener::class.java)
            manager = m
            component = cn
            runCatching { m.addOnActiveSessionsChangedListener(sessionsListener, cn, handler) }
            refresh()
        }
    }

    fun stop() {
        handler.post {
            runCatching { manager?.removeOnActiveSessionsChangedListener(sessionsListener) }
            setController(null)
            manager = null
        }
    }

    /** Tells a freshly connected Mac what's playing. */
    fun announce() {
        handler.post { last = ""; report(true) }
    }

    /** "toggle", "play", "pause", "next" or "prev", from the Mac. */
    fun command(cmd: String) {
        handler.post {
            val c = controller ?: return@post
            val tc = c.transportControls
            when (cmd) {
                "toggle" -> if (isPlaying(c)) tc.pause() else tc.play()
                "play" -> tc.play()
                "pause" -> tc.pause()
                "next" -> tc.skipToNext()
                "prev" -> tc.skipToPrevious()
            }
        }
    }

    private fun refresh() {
        val m = manager ?: return
        val cn = component ?: return
        pick(runCatching { m.getActiveSessions(cn) }.getOrDefault(emptyList()))
    }

    /** The session that's playing, else the most recent one. */
    private fun pick(list: List<MediaController>) {
        val best = list.firstOrNull { isPlaying(it) } ?: list.firstOrNull()
        if (best?.sessionToken != controller?.sessionToken) setController(best)
        report(false)
    }

    private fun setController(c: MediaController?) {
        runCatching { controller?.unregisterCallback(callback) }
        controller = c
        c?.registerCallback(callback, handler)
    }

    private fun isPlaying(c: MediaController): Boolean {
        val s = c.playbackState?.state
        return s == PlaybackState.STATE_PLAYING || s == PlaybackState.STATE_BUFFERING
    }

    private fun report(force: Boolean) {
        val c = controller
        val j = JSONObject().put("t", "media")
        if (c == null || c.metadata == null) {
            j.put("active", false)
        } else {
            val md = c.metadata
            val artist = md?.getString(MediaMetadata.METADATA_KEY_ARTIST) ?: md?.getString(MediaMetadata.METADATA_KEY_ALBUM_ARTIST)
            j.put("active", true)
                .put("app", label(c.packageName))
                .put("pkg", c.packageName)
                .put("title", md?.getString(MediaMetadata.METADATA_KEY_TITLE).orEmpty().take(120))
                .put("artist", artist.orEmpty().take(120))
                .put("playing", isPlaying(c))
        }
        val s = j.toString()
        // Playback position updates also arrive here; only real changes go to the Mac
        if (force || s != last) {
            last = s
            HopLink.sendNow(j)
        }
    }

    private fun label(pkg: String): String = runCatching {
        val pm = app!!.packageManager
        pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString()
    }.getOrDefault(pkg)
}

/**
 * The phone's Do Not Disturb, switched from the Mac. A notification listener may ask for it without the separate
 * "Do Not Disturb access" permission.
 */
object DndBridge {
    fun set(on: Boolean) {
        val l = NotifBridge.listener ?: return
        runCatching {
            l.requestInterruptionFilter(
                if (on) NotificationListenerService.INTERRUPTION_FILTER_PRIORITY else NotificationListenerService.INTERRUPTION_FILTER_ALL,
            )
        }
    }

    /** Tells the Mac whether Do Not Disturb is on (when connecting and whenever it changes). */
    fun report(listener: NotificationListenerService? = NotifBridge.listener) {
        val filter = runCatching { listener?.currentInterruptionFilter }.getOrNull() ?: return
        if (filter == 0) return // not connected yet
        HopLink.sendNow(JSONObject().put("t", "dnd-state").put("on", filter != NotificationListenerService.INTERRUPTION_FILTER_ALL))
    }
}

/** New text messages written on the Mac, sent from the phone's own number. Off until the user allows "Send texts". */
object SmsSender {
    fun allowed(ctx: Context) =
        ctx.checkSelfPermission(Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED

    fun send(ctx: Context, to: String, text: String) {
        val number = to.filter { it.isDigit() || it == '+' }
        val body = text.take(2_000)
        val ok = allowed(ctx) && number.length in 3..20 && body.isNotBlank() && runCatching {
            val sm = ctx.getSystemService(SmsManager::class.java)
            sm.sendMultipartTextMessage(number, null, sm.divideMessage(body), null, null)
        }.isSuccess
        val why = when {
            !allowed(ctx) -> "Allow \"Send texts from Mac\" in Hop on the phone"
            number.length !in 3..20 -> "That doesn't look like a phone number"
            body.isBlank() -> "The message is empty"
            !ok -> "The phone couldn't send it"
            else -> ""
        }
        HopLink.sendNow(JSONObject().put("t", "sms-sent").put("ok", ok).put("to", number).put("why", why))
    }
}

/**
 * The Mac asked for the phone's hotspot (over Bluetooth, since the Mac has no network to the phone yet). Android
 * doesn't let apps switch the hotspot on, so this shows a notification that opens the hotspot settings in one tap.
 */
object HotspotPrompt {
    private var lastShown = 0L

    @Synchronized
    fun show(ctx: Context) {
        val now = SystemClock.elapsedRealtime()
        if (lastShown != 0L && now - lastShown < 60_000) return // the Mac keeps asking for a minute; one notification
        lastShown = now
        val pm = ctx.packageManager
        val candidates = listOf(
            Intent("android.settings.TETHER_SETTINGS"),
            Intent().setClassName("com.android.settings", "com.android.settings.TetherSettings"),
            Intent(Settings.ACTION_WIRELESS_SETTINGS),
        )
        val open = candidates.firstOrNull { it.resolveActivity(pm) != null } ?: Intent(Settings.ACTION_WIRELESS_SETTINGS)
        Notify.show(ctx, "Your Mac would like your hotspot", "Tap to open hotspot settings and turn it on.", open)
    }
}
