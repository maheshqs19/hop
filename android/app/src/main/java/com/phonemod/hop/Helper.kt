package com.phonemod.hop

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import org.json.JSONObject
import java.io.File

/**
 * Hop's side of the Hop helper (see helper/HopHelper.kt), which the Mac starts on the phone over adb. Commands go to
 * the helper as a small file in Hop's own folder; answers come back as a broadcast only the shell or the system can
 * send. Everything still works without the helper, with one more tap (a notification, or the Quick Settings tile).
 */
object Helper {
    private val handler = Handler(Looper.getMainLooper())
    /** When the helper last said hello or acknowledged a command (elapsed realtime). */
    @Volatile var lastSeen = 0L
        private set
    private var waiting: ((Boolean) -> Unit)? = null
    private var acked = false

    fun dir(ctx: Context): File? = ctx.getExternalFilesDir("helper")?.apply { mkdirs() }

    val running: Boolean get() = lastSeen != 0L

    /** Asks the helper to say hello (to show whether it's running). */
    fun ping(ctx: Context) { dir(ctx)?.let { runCatching { File(it, "cmd").writeText("ping") } } }

    /// Turns the hotspot on through the helper. `done(false)` if the helper isn't there (no answer within 2.5 s) or
    /// Android refused, so the caller can fall back to the notification.
    fun hotspotOn(ctx: Context, done: (Boolean) -> Unit) {
        val folder = dir(ctx)
        if (folder == null || runCatching { File(folder, "cmd").writeText("hotspot-on") }.isFailure) { done(false); return }
        // Keep the phone awake for the moment the helper needs to see the command and switch the hotspot on
        val wake = ctx.getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Hop:hotspot")
        wake.acquire(15_000)
        handler.post {
            acked = false
            waiting = { ok -> runCatching { wake.release() }; done(ok) }
            handler.postDelayed({ if (!acked) finish(false) }, 2_500)
            handler.postDelayed({ finish(false) }, 14_000)
        }
    }

    private fun finish(ok: Boolean) {
        val w = waiting ?: return
        waiting = null
        w(ok)
    }

    fun onEvent(ctx: Context, intent: Intent, async: () -> BroadcastReceiver.PendingResult) {
        lastSeen = SystemClock.elapsedRealtime()
        when (intent.getStringExtra("event")) {
            "ack" -> handler.post { acked = true }
            "hotspot" -> handler.post { finish(intent.getStringExtra("result") == "0") }
            // Copied on the phone, seen by the helper: straight to the Mac's clipboard
            "clip-text" -> intent.getStringExtra("text")?.takeIf { it.isNotEmpty() }?.let {
                HopLink.sendNow(JSONObject().put("t", "phone-clip").put("text", it))
            }
            "clip-image" -> {
                val f = intent.getStringExtra("path")?.let(::File)
                val folder = dir(ctx)
                // Only files in Hop's own helper folder
                if (f == null || folder == null || f.parentFile?.canonicalPath != folder.canonicalPath || !f.exists()) return
                if (HopLink.state.value !is LinkState.Connected) { f.delete(); return }
                val pending = async()
                HopLink.launch {
                    try {
                        HopLink.sendFile(f.name, f.length(), intent.getStringExtra("mime") ?: "image/png", f.inputStream(),
                            meta = mapOf("clip" to true, "auto" to true))
                    } finally {
                        f.delete()
                        pending.finish()
                    }
                }
            }
        }
    }
}

/**
 * Answers from the Hop helper. Protected by the DUMP permission: the shell and the system hold it, apps can't, so
 * nothing else on the phone can pretend to be the helper.
 */
class HelperReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        HopLink.init(context)
        Helper.onEvent(context, intent) { goAsync() }
    }
}

/** Share → "Copy to Mac": puts a shared image or text straight on the Mac's clipboard, ready to paste. */
class CopyToMacActivity : HandoffActivity() {
    @Suppress("DEPRECATION")
    private fun uri(): Uri? = intent.getParcelableExtra(Intent.EXTRA_STREAM)

    override fun confirmText(): String =
        if (uri() != null) "This image" else intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString().orEmpty().trim().take(140)

    override suspend fun deliver(): String? {
        uri()?.let { return sendUris(listOf(it), mapOf("clip" to true)) }
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.takeIf { it.isNotBlank() }
            ?: return fail("There was nothing to copy.")
        if (!HopLink.sendJson(JSONObject().put("t", "phone-clip").put("text", text))) return fail("Your Mac isn't connected.")
        return "Copied on your Mac"
    }
}
