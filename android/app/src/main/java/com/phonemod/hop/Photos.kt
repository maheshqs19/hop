package com.phonemod.hop

import android.Manifest
import android.content.ContentResolver
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Base64
import android.util.Size
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream

/**
 * Screenshots taken on the phone go to the Mac by themselves, and the Mac's menu shows the latest photos as
 * thumbnails (click one to get the full photo). Needs the Photos permission; only ever sent to the paired Mac.
 */
object PhotoWatcher {
    private const val PREFS = "hop_prefs"
    private val handler = Handler(Looper.getMainLooper())
    private var app: Context? = null
    private var observer: ContentObserver? = null
    /** Screenshots already sent, so each goes once (the media database reports a new image several times). */
    private val sent = LinkedHashSet<Long>()
    private val refreshRecent = Runnable { HopLink.launch { sendRecent() } }

    private data class Image(val id: Long, val name: String, val size: Long, val mime: String) {
        val uri: Uri get() = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)
    }

    val permission: String
        get() = if (Build.VERSION.SDK_INT >= 33) Manifest.permission.READ_MEDIA_IMAGES else Manifest.permission.READ_EXTERNAL_STORAGE

    fun allowed(ctx: Context) = ctx.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    fun screenshotsOn(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean("screenshotsToMac", true)
    fun setScreenshotsOn(ctx: Context, on: Boolean) =
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean("screenshotsToMac", on).apply()

    /** Starts watching for new images; cheap to call again (e.g. right after the permission is granted). */
    @Synchronized
    fun start(ctx: Context) {
        if (observer != null || !allowed(ctx)) return
        val a = ctx.applicationContext
        app = a
        // Anything already there isn't new: only screenshots taken from now on are sent
        query(a, null, null, 1).firstOrNull()?.let { synchronized(sent) { sent.add(it.id) } }
        val o = object : ContentObserver(handler) {
            override fun onChange(selfChange: Boolean, uri: Uri?) = changed()
        }
        a.contentResolver.registerContentObserver(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, true, o)
        observer = o
    }

    /** A freshly connected Mac gets the latest thumbnails. */
    fun announce() = HopLink.launch { sendRecent() }

    /** The Mac clicked a thumbnail: send that photo in full. */
    fun sendPhoto(id: Long) = HopLink.launch {
        val a = app ?: return@launch
        query(a, "${MediaStore.MediaColumns._ID} = ?", arrayOf(id.toString()), 1).firstOrNull()?.let { send(a, it, "photo") }
    }

    private fun changed() {
        HopLink.launch { checkScreenshots() }
        // Photos often arrive in bursts; refresh the Mac's thumbnails once things settle
        handler.removeCallbacks(refreshRecent)
        handler.postDelayed(refreshRecent, 2_000)
    }

    private suspend fun checkScreenshots() {
        val a = app ?: return
        if (!screenshotsOn(a) || HopLink.state.value !is LinkState.Connected) return
        val since = System.currentTimeMillis() / 1000 - 60
        // Pixel keeps them in Pictures/Screenshots, Galaxy in DCIM/Screenshots
        val fresh = query(a, "${MediaStore.MediaColumns.DATE_ADDED} >= ? AND ${MediaStore.MediaColumns.RELATIVE_PATH} LIKE ?",
            arrayOf(since.toString(), "%Screenshot%"), 3)
        for (img in fresh.reversed()) {
            val isNew = synchronized(sent) {
                val added = sent.add(img.id)
                while (sent.size > 50) sent.remove(sent.first())
                added
            }
            if (isNew) send(a, img, "screenshot")
        }
    }

    private suspend fun send(a: Context, img: Image, kind: String) {
        if (img.size <= 0) return
        val stream = runCatching { a.contentResolver.openInputStream(img.uri) }.getOrNull() ?: return
        HopLink.sendFile(img.name, img.size, img.mime, stream, meta = mapOf("kind" to kind))
    }

    private fun sendRecent() {
        val a = app ?: return
        if (!allowed(a) || HopLink.state.value !is LinkState.Connected) return
        val items = JSONArray()
        for (img in query(a, null, null, 12)) {
            val thumb = runCatching { a.contentResolver.loadThumbnail(img.uri, Size(144, 144), null) }.getOrNull() ?: continue
            val out = ByteArrayOutputStream()
            thumb.compress(Bitmap.CompressFormat.JPEG, 70, out)
            items.put(JSONObject().put("id", img.id).put("name", img.name)
                .put("thumb", Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)))
        }
        HopLink.sendNow(JSONObject().put("t", "photos").put("items", items))
    }

    /** Newest images first. Pending (still being written) ones are left out by the media database itself. */
    private fun query(a: Context, selection: String?, args: Array<String>?, limit: Int): List<Image> {
        val projection = arrayOf(
            MediaStore.MediaColumns._ID, MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.SIZE, MediaStore.MediaColumns.MIME_TYPE,
        )
        val queryArgs = Bundle().apply {
            if (selection != null) putString(ContentResolver.QUERY_ARG_SQL_SELECTION, selection)
            if (args != null) putStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS, args)
            putStringArray(ContentResolver.QUERY_ARG_SORT_COLUMNS, arrayOf(MediaStore.MediaColumns.DATE_ADDED))
            putInt(ContentResolver.QUERY_ARG_SORT_DIRECTION, ContentResolver.QUERY_SORT_DIRECTION_DESCENDING)
            putInt(ContentResolver.QUERY_ARG_LIMIT, limit)
        }
        val list = mutableListOf<Image>()
        runCatching {
            a.contentResolver.query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, projection, queryArgs, null)?.use { c ->
                while (c.moveToNext()) {
                    list += Image(c.getLong(0), c.getString(1) ?: "photo.jpg", c.getLong(2), c.getString(3) ?: "image/jpeg")
                }
            }
        }
        return list
    }
}
