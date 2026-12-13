package com.phonemod.hop

import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Paint
import android.graphics.RectF
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import com.google.mlkit.vision.documentscanner.GmsDocumentScannerOptions
import com.google.mlkit.vision.documentscanner.GmsDocumentScanning
import com.google.mlkit.vision.documentscanner.GmsDocumentScanningResult
import kotlinx.coroutines.delay
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream

/**
 * Requests from the paired Mac to take a photo, scan a document, draw a sketch or mark up an image ("Continuity
 * Camera"). The Mac announces each request over the encrypted link first; the capture screen only works for a
 * request announced in the last few minutes, so nothing else can make the phone send a photo to the Mac.
 */
object CaptureRequests {
    private val pending = HashMap<String, Pair<String, Long>>() // req -> (kind, expiry)

    @Synchronized
    fun announce(req: String, kind: String) {
        val now = SystemClock.elapsedRealtime()
        pending.entries.removeAll { it.value.second < now }
        pending[req] = kind to now + 5 * 60_000
    }

    @Synchronized
    fun kind(req: String?): String? {
        req ?: return null
        val p = pending[req] ?: return null
        return if (p.second > SystemClock.elapsedRealtime()) p.first else null
    }

    @Synchronized
    fun done(req: String) { pending.remove(req) }

    fun dir(ctx: Context) = File(ctx.cacheDir, "capture").apply { mkdirs() }

    /** The image the Mac sent to mark up, once it has arrived. */
    fun markupSource(ctx: Context, req: String) = dir(ctx).listFiles()?.firstOrNull { it.name.startsWith("markup-$req.") }

    fun intent(ctx: Context, req: String, kind: String) =
        Intent(ctx, CaptureActivity::class.java).putExtra("req", req).putExtra("kind", kind)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)

    /** The Mac couldn't open the screen itself (no debugging connection): a notification does it in one tap. */
    fun notify(ctx: Context, req: String) {
        val kind = kind(req) ?: return
        val what = when (kind) {
            "scan" -> "scan a document"
            "sketch" -> "draw a sketch"
            "markup" -> "mark up an image"
            else -> "take a photo"
        }
        Notify.show(ctx, "Your Mac would like you to $what", "Tap to start.", intent(ctx, req, kind))
    }
}

/** The capture screen, opened by the Mac. Sends the result back over the encrypted link and closes. */
class CaptureActivity : ComponentActivity() {
    private var req = ""
    private var photoFile: File? = null

    private val takePhoto = registerForActivityResult(ActivityResultContracts.TakePicture()) { ok ->
        val f = photoFile
        if (ok && f != null && f.length() > 0) send(f, "image/jpeg") else cancelCapture()
    }

    private val scanner = registerForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { result ->
        val scan = GmsDocumentScanningResult.fromActivityResultIntent(result.data)
        if (result.resultCode != RESULT_OK || scan == null) { cancelCapture(); return@registerForActivityResult }
        val pages = scan.pages.orEmpty()
        // One page goes back as a picture (fits anywhere); several as one PDF
        val uri = if (pages.size == 1) pages[0].imageUri else scan.pdf?.uri
        val mime = if (pages.size == 1) "image/jpeg" else "application/pdf"
        val out = File(CaptureRequests.dir(this), "scan-$req.${if (pages.size == 1) "jpg" else "pdf"}")
        val copied = uri != null && runCatching {
            contentResolver.openInputStream(uri)!!.use { input -> FileOutputStream(out).use { input.copyTo(it) } }
        }.isSuccess
        if (copied) send(out, mime) else cancelCapture()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        req = intent.getStringExtra("req").orEmpty()
        val asked = intent.getStringExtra("kind")
        val kind = CaptureRequests.kind(req)
        if (kind == null) {
            // The Mac opens this screen over adb right after sending the request over the link, and adb can win the
            // race: give the request a few seconds to arrive before deciding nobody asked
            val main = Handler(Looper.getMainLooper())
            var tries = 0
            main.post(object : Runnable {
                override fun run() {
                    val k = CaptureRequests.kind(req)
                    when {
                        k != null && k == asked -> start(k, null)
                        k != null || ++tries > 30 -> finish()
                        else -> main.postDelayed(this, 100)
                    }
                }
            })
            return
        }
        if (kind != asked) { finish(); return }
        start(kind, savedInstanceState)
    }

    private fun start(kind: String, savedInstanceState: Bundle?) {
        if (isFinishing || isDestroyed) return
        // Wake the screen and ask to unlock, so it's ready the moment you pick up the phone
        setTurnScreenOn(true)
        setShowWhenLocked(true)
        getSystemService(KeyguardManager::class.java).requestDismissKeyguard(this, null)
        enableEdgeToEdge()
        // Coming back from the camera or scanner after Android recreated this screen: just wait for the result
        if (savedInstanceState != null && (kind == "photo" || kind == "scan")) return
        when (kind) {
            "photo" -> {
                val f = File(CaptureRequests.dir(this), "photo-$req.jpg").also { photoFile = it }
                takePhoto.launch(FileProvider.getUriForFile(this, "$packageName.files", f))
            }
            "scan" -> {
                val options = GmsDocumentScannerOptions.Builder()
                    .setGalleryImportAllowed(false)
                    .setPageLimit(30)
                    .setResultFormats(GmsDocumentScannerOptions.RESULT_FORMAT_JPEG, GmsDocumentScannerOptions.RESULT_FORMAT_PDF)
                    .setScannerMode(GmsDocumentScannerOptions.SCANNER_MODE_FULL)
                    .build()
                GmsDocumentScanning.getClient(options).getStartScanIntent(this)
                    .addOnSuccessListener { scanner.launch(IntentSenderRequest.Builder(it).build()) }
                    .addOnFailureListener { cancelCapture() }
            }
            else -> setContent {
                HopTheme {
                    var background by remember { mutableStateOf<Bitmap?>(null) }
                    var waiting by remember { mutableStateOf(kind == "markup") }
                    if (kind == "markup") {
                        androidx.compose.runtime.LaunchedEffect(Unit) {
                            // The image comes over the link just before; give it a few seconds
                            repeat(40) {
                                CaptureRequests.markupSource(this@CaptureActivity, req)?.let { f ->
                                    background = BitmapFactory.decodeFile(f.path)
                                    waiting = false
                                    return@LaunchedEffect
                                }
                                delay(250)
                            }
                            this@CaptureActivity.cancelCapture()
                        }
                    }
                    if (waiting) {
                        Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background), contentAlignment = Alignment.Center) {
                            CircularProgressIndicator()
                        }
                    } else {
                        SketchScreen(
                            title = if (kind == "markup") "Mark up for your Mac" else "Sketch for your Mac",
                            background = background,
                            onCancel = { cancelCapture() },
                            onDone = { bitmap ->
                                val out = File(CaptureRequests.dir(this), "$kind-$req-out.png")
                                FileOutputStream(out).use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
                                send(out, "image/png")
                            },
                        )
                    }
                }
            }
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putString("photo", photoFile?.path)
    }

    override fun onRestoreInstanceState(savedInstanceState: Bundle) {
        super.onRestoreInstanceState(savedInstanceState)
        photoFile = savedInstanceState.getString("photo")?.let(::File)
    }

    private fun send(file: File, mime: String) {
        val r = req
        CaptureRequests.done(r)
        HopLink.launch {
            HopLink.sendFile(file.name, file.length(), mime, file.inputStream(), meta = mapOf("kind" to "capture", "req" to r))
            file.delete()
        }
        finish()
    }

    private fun cancelCapture() {
        CaptureRequests.done(req)
        HopLink.sendNow(JSONObject().put("t", "capture-cancel").put("req", req))
        finish()
    }
}

/** One pen stroke: points with their pen pressure. */
private class Stroke(val color: Color, val width: Float) {
    val points = ArrayList<Offset>()
    val pressures = ArrayList<Float>()
}

/**
 * A simple, quick drawing canvas: draw with a finger or stylus (pressure-sensitive), a few pen colours, Undo and
 * Clear. With a background image it's markup: the drawing is laid over the image at its full resolution.
 */
@Composable
private fun SketchScreen(title: String, background: Bitmap?, onCancel: () -> Unit, onDone: (Bitmap) -> Unit) {
    val strokes = remember { mutableStateListOf<Stroke>() }
    var redraw by remember { mutableIntStateOf(0) }
    var canvasSize by remember { mutableStateOf(IntSize.Zero) }
    val inks = listOf(Color(0xFF1C1C1E), Color(0xFF0A84FF), Color(0xFFFF453A), Color(0xFF30D158), Color(0xFFFFD60A))
    var ink by remember { mutableStateOf(inks[if (background != null) 2 else 0]) }
    val paper = if (background == null) Color.White else Color.Black

    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).safeDrawingPadding()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = onCancel) { Text("Cancel") }
            Text(title, Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
            Button(
                onClick = { if (canvasSize != IntSize.Zero) onDone(render(strokes, canvasSize, background)) },
                enabled = strokes.isNotEmpty() || background != null,
            ) { Text("Send to Mac") }
        }
        Box(Modifier.weight(1f).fillMaxWidth().background(paper).onSizeChanged { canvasSize = it }) {
            if (background != null) {
                Image(background.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Fit)
            }
            Canvas(
                Modifier.fillMaxSize().pointerInput(ink) {
                    awaitEachGesture {
                        val down = awaitFirstDown()
                        val stroke = Stroke(ink, if (ink == inks[4]) 26f else 7f)
                        stroke.points += down.position
                        stroke.pressures += down.pressure
                        strokes += stroke
                        do {
                            val event = awaitPointerEvent()
                            event.changes.forEach { c ->
                                stroke.points += c.position
                                stroke.pressures += c.pressure
                                c.consume()
                            }
                            redraw++
                        } while (event.changes.any { it.pressed })
                    }
                },
            ) {
                redraw.let { } // read so every new point repaints
                strokes.forEach { s ->
                    val alpha = if (s.color == inks[4]) 0.45f else 1f
                    for (i in 1 until s.points.size) {
                        drawLine(s.color.copy(alpha = alpha), s.points[i - 1], s.points[i],
                            strokeWidth = s.width * (0.5f + s.pressures[i].coerceIn(0f, 1.5f)), cap = StrokeCap.Round)
                    }
                    if (s.points.size == 1) drawCircle(s.color, s.width / 2, s.points[0])
                }
            }
        }
        Row(Modifier.fillMaxWidth().padding(12.dp), horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
            inks.forEach { c ->
                Box(
                    Modifier.size(if (c == ink) 34.dp else 28.dp).background(c, CircleShape)
                        .border(2.dp, if (c == ink) MaterialTheme.colorScheme.primary else Color.Transparent, CircleShape)
                        .clickable { ink = c },
                )
            }
            Spacer(Modifier.weight(1f))
            TextButton(onClick = { if (strokes.isNotEmpty()) strokes.removeAt(strokes.lastIndex) }, enabled = strokes.isNotEmpty()) { Text("Undo") }
            TextButton(onClick = { strokes.clear() }, enabled = strokes.isNotEmpty()) { Text("Clear") }
        }
    }
}

/**
 * The finished picture. A sketch: the drawing on a transparent background, at screen size. Markup: the drawing laid
 * over the image at the image's own resolution.
 */
private fun render(strokes: List<Stroke>, view: IntSize, background: Bitmap?): Bitmap {
    val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { strokeCap = Paint.Cap.ROUND; style = Paint.Style.STROKE }
    if (background == null) {
        val out = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        val canvas = android.graphics.Canvas(out)
        drawStrokes(canvas, strokes, paint, scale = 1f, dx = 0f, dy = 0f)
        return out
    }
    val out = background.copy(Bitmap.Config.ARGB_8888, true)
    val canvas = android.graphics.Canvas(out)
    // Where the image sat on screen (fitted, centred), to map the strokes onto the full-size image
    val fit = minOf(view.width / background.width.toFloat(), view.height / background.height.toFloat())
    val shown = RectF(0f, 0f, background.width * fit, background.height * fit)
    shown.offset((view.width - shown.width()) / 2, (view.height - shown.height()) / 2)
    drawStrokes(canvas, strokes, paint, scale = 1 / fit, dx = -shown.left, dy = -shown.top)
    return out
}

private fun drawStrokes(canvas: android.graphics.Canvas, strokes: List<Stroke>, paint: Paint, scale: Float, dx: Float, dy: Float) {
    for (s in strokes) {
        val highlighter = s.color == Color(0xFFFFD60A)
        paint.color = s.color.copy(alpha = if (highlighter) 0.45f else 1f).toArgb()
        for (i in 1 until s.points.size) {
            paint.strokeWidth = s.width * (0.5f + s.pressures[i].coerceIn(0f, 1.5f)) * scale
            val a = s.points[i - 1]
            val b = s.points[i]
            canvas.drawLine((a.x + dx) * scale, (a.y + dy) * scale, (b.x + dx) * scale, (b.y + dy) * scale, paint)
        }
        if (s.points.size == 1) {
            paint.style = Paint.Style.FILL
            val p = s.points[0]
            canvas.drawCircle((p.x + dx) * scale, (p.y + dy) * scale, s.width / 2 * scale, paint)
            paint.style = Paint.Style.STROKE
        }
    }
}
