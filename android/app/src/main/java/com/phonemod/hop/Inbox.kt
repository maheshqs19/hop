package com.phonemod.hop

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Environment
import android.os.StatFs
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import androidx.core.app.NotificationCompat
import androidx.core.content.FileProvider
import org.json.JSONObject
import java.io.DataInputStream
import java.io.File
import java.io.FileOutputStream
import java.io.OutputStream

/** Handles what the Mac sends: text lands on the clipboard (links can be opened), files go to Downloads/Hop. */
class Inbox(private val ctx: Context) {
    private var fileUri: Uri? = null
    private var fileOut: OutputStream? = null
    private var fileName = ""
    private var remaining = 0L
    /** An image from the Mac's clipboard, written to Hop's private cache and then put on the phone's clipboard. */
    private var clipFile: File? = null
    /** An image to mark up, for the capture screen. */
    private var markupFile: File? = null

    fun run(input: DataInputStream, crypto: SessionCrypto) {
        try {
            while (true) {
                val plain = crypto.open(Frames.read(input))
                HopLink.lastHeard = android.os.SystemClock.elapsedRealtime()
                if (plain[0].toInt() == 1) { chunk(plain); continue }
                val msg = JSONObject(String(plain, 1, plain.size - 1))
                when (msg.optString("t")) {
                    "text" -> text(msg.optString("text"))
                    "file" -> if (msg.optString("kind") == "markup-src") startMarkupSource(msg) else
                        startFile(msg.optString("name", "file"), msg.optLong("size"), msg.optBoolean("clip", false))
                    // Universal clipboard from the Mac: quietly replaces the phone's clipboard
                    "clip" -> msg.optString("text").takeIf { it.isNotEmpty() }?.let {
                        ctx.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("Hop", it))
                    }
                    "notif-reply" -> NotifBridge.reply(ctx, msg.optString("id"), msg.optString("text"))
                    "notif-dismiss" -> NotifBridge.dismiss(msg.optString("id"))
                    "notif-open" -> NotifBridge.open(ctx, msg.optString("id"))
                    "call-answer" -> NotifBridge.answer(ctx)
                    "call-decline" -> NotifBridge.decline(ctx)
                    "ring" -> Ringer.ring(ctx)
                    "ring-stop" -> Ringer.stop(ctx)
                    // The paired Mac wants the phone window without a cable: switch encrypted wireless debugging on
                    // if allowed ("enable"), and say where it listens
                    "adb-wifi" -> HopLink.launch { AdbWifi.report(ctx, enable = msg.optBoolean("enable", false)) }
                    "media-cmd" -> MediaBridge.command(msg.optString("cmd"))
                    "live-open" -> LiveBridge.open(ctx, msg.optString("key"))
                    // Continuity Camera: the Mac announces a request, then opens the capture screen itself over adb,
                    // or asks for a notification when it can't
                    "capture-req" -> CaptureRequests.announce(msg.optString("req"), msg.optString("kind"))
                    // The Mac's phone camera window is open: report how the phone is held so it can keep the picture upright
                    "cam-orient" -> if (msg.optBoolean("on")) CameraOrientation.start(ctx, msg.optString("facing")) else CameraOrientation.stop()
                    "capture-notify" -> CaptureRequests.notify(ctx, msg.optString("req"))
                    "dnd" -> DndBridge.set(msg.optBoolean("on"))
                    "sms-send" -> { val to = msg.optString("to"); val body = msg.optString("text"); HopLink.launch { SmsSender.send(ctx, to, body) } }
                    "photo-get" -> PhotoWatcher.sendPhoto(msg.optLong("id"))
                    "photos-refresh" -> PhotoWatcher.announce()
                    "near-calibrate" -> {
                        val r = NearScanner.calibrate(ctx)
                        HopLink.sendNow(JSONObject().put("t", "near-calibrated").put("ok", r != null).put("rssi", r ?: 0))
                    }
                }
            }
        } finally {
            // A transfer cut off midway leaves no half-written file behind
            fileOut?.close()
            fileUri?.let { ctx.contentResolver.delete(it, null, null) }
            clipFile?.delete()
        }
    }

    private fun text(text: String) {
        if (text.isBlank()) return
        ctx.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("From Mac", text))
        val isLink = text.trim().let { (it.startsWith("http://") || it.startsWith("https://")) && ' ' !in it }
        val tap = if (isLink) Intent(Intent.ACTION_VIEW, Uri.parse(text.trim())) else null
        Notify.show(ctx, if (isLink) "Link from Mac" else "Copied from Mac", text.take(200), tap)
    }

    /** An image from the Mac to mark up: kept privately for the capture screen, which is waiting for it. */
    private fun startMarkupSource(msg: JSONObject) {
        val req = msg.optString("req").filter { it.isLetterOrDigit() || it == '-' }.take(40)
        startFile(msg.optString("name", "image.png"), msg.optLong("size"), clip = false, privateTo = if (req.isEmpty()) null else
            File(CaptureRequests.dir(ctx), "markup-$req." + msg.optString("name").substringAfterLast('.', "png").filter { it.isLetterOrDigit() }.take(5)))
    }

    private fun startFile(rawName: String, size: Long, clip: Boolean = false, privateTo: File? = null) {
        // A new file before the last one finished: drop the partial one
        fileOut?.close()
        fileOut = null
        fileUri?.let { ctx.contentResolver.delete(it, null, null) }
        fileUri = null
        clipFile?.delete()
        clipFile = null
        markupFile?.delete()
        markupFile = null
        fileName = rawName.substringAfterLast('/')
        remaining = size
        if (privateTo != null) {
            if (size < 0 || size > 40L shl 20 || CaptureRequests.kind(privateTo.name.removePrefix("markup-").substringBeforeLast('.')) == null) return
            markupFile = privateTo
            fileOut = FileOutputStream(privateTo)
            if (size == 0L) finishFile(null)
            return
        }
        if (clip) {
            // Copied on the Mac: goes on the clipboard, not into Downloads. Kept private to Hop, shared through the
            // clipboard only with the app you paste into
            if (size < 0 || size > 25L shl 20) return
            val dir = File(ctx.cacheDir, "clip").apply { mkdirs(); listFiles()?.forEach { it.delete() } }
            val ext = fileName.substringAfterLast('.', "png").lowercase().filter { it.isLetterOrDigit() }.take(5)
            val f = File(dir, "clip-${System.currentTimeMillis()}.$ext")
            clipFile = f
            fileOut = FileOutputStream(f)
            if (size == 0L) finishFile(null)
            return
        }
        // Keep some room free rather than filling the phone
        if (size < 0 || StatFs(Environment.getExternalStorageDirectory().path).availableBytes - size < 500L shl 20) {
            Notify.show(ctx, "Not enough space", "$fileName from your Mac wasn't saved.", null)
            return
        }
        val ext = fileName.substringAfterLast('.', "").lowercase()
        val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "application/octet-stream"
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, fileName)
            put(MediaStore.Downloads.MIME_TYPE, mime)
            put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/Hop")
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        fileUri = ctx.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
        fileOut = fileUri?.let { ctx.contentResolver.openOutputStream(it) }
        if (size == 0L) finishFile(mime)
    }

    private fun chunk(plain: ByteArray) {
        val out = fileOut ?: return
        out.write(plain, 1, plain.size - 1)
        remaining -= plain.size - 1
        if (remaining <= 0) finishFile(null)
    }

    private fun finishFile(knownMime: String?) {
        fileOut?.close()
        fileOut = null
        if (markupFile != null) { markupFile = null; return } // the capture screen picks it up
        clipFile?.let { f ->
            clipFile = null
            val uri = FileProvider.getUriForFile(ctx, "${ctx.packageName}.files", f)
            ctx.getSystemService(ClipboardManager::class.java)
                .setPrimaryClip(ClipData.newUri(ctx.contentResolver, "Image from Mac", uri))
            return
        }
        val uri = fileUri ?: return
        fileUri = null
        ctx.contentResolver.update(uri, ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }, null, null)
        val mime = knownMime ?: ctx.contentResolver.getType(uri) ?: "*/*"
        val open = Intent(Intent.ACTION_VIEW).setDataAndType(uri, mime).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        Notify.show(ctx, "Received from Mac", "$fileName · saved in Downloads/Hop", open)
    }
}

object Notify {
    private const val CHANNEL = "hop"

    fun show(ctx: Context, title: String, text: String, tap: Intent? = null) {
        val nm = ctx.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "From your Mac", NotificationManager.IMPORTANCE_HIGH))
        val pi = tap?.let {
            PendingIntent.getActivity(ctx, text.hashCode(), it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        }
        val n = NotificationCompat.Builder(ctx, CHANNEL)
            .setSmallIcon(R.drawable.ic_hop)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setContentIntent(pi)
            .setAutoCancel(true)
            .build()
        runCatching { nm.notify(System.currentTimeMillis().toInt(), n) }
    }
}
