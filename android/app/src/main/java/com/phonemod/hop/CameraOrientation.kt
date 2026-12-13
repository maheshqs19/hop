package com.phonemod.hop

import android.content.Context
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.os.Handler
import android.os.Looper
import android.view.OrientationEventListener
import org.json.JSONObject
import kotlin.math.abs
import kotlin.math.min

/**
 * The phone camera window on the Mac shows the camera's raw picture, which is fixed to the phone's body: sideways when
 * the phone is held upright. While that window is open the Mac asks for the phone's orientation, and this works out
 * how far the picture must turn to look upright (the same sum Android uses for a photo's orientation) and sends it
 * whenever it changes. Only runs while the Mac's camera window is open; the motion sensor is off otherwise.
 */
object CameraOrientation {
    private val main = Handler(Looper.getMainLooper())
    private var listener: OrientationEventListener? = null
    private var sensor = 90
    private var front = false
    private var quadrant = 0 // how the phone is held, snapped to 0, 90, 180 or 270
    private var sent = -1
    private val stopLater = Runnable { stop() }

    fun start(ctx: Context, facing: String) {
        main.post {
            front = facing == "front"
            sensor = sensorOrientation(ctx, front) ?: if (front) 270 else 90
            sent = -1
            if (listener == null) {
                listener = object : OrientationEventListener(ctx.applicationContext) {
                    override fun onOrientationChanged(degrees: Int) {
                        if (degrees == ORIENTATION_UNKNOWN) return // lying flat: keep the last
                        val near = ((degrees + 45) / 90 * 90) % 360
                        val off = abs(degrees - near).let { min(it, 360 - it) }
                        // Turn only once well into the new position, so it doesn't flicker around 45°
                        if (near != quadrant && off <= 30) {
                            quadrant = near
                            report()
                        }
                    }
                }.also { if (it.canDetectOrientation()) it.enable() }
            }
            report()
            // If the Mac never says stop (it went to sleep, say), don't leave the sensor on
            main.removeCallbacks(stopLater)
            main.postDelayed(stopLater, 2 * 60 * 60_000L)
        }
    }

    fun stop() {
        main.post {
            listener?.disable()
            listener = null
            main.removeCallbacks(stopLater)
        }
    }

    /** The clockwise turn the picture needs, worked out like CaptureRequest.JPEG_ORIENTATION. */
    private fun report() {
        val held = if (front) -quadrant else quadrant
        val degrees = (sensor + held + 360) % 360
        if (degrees == sent) return
        sent = degrees
        HopLink.sendNow(JSONObject().put("t", "cam-rotation").put("deg", degrees).put("mirror", front))
    }

    /** How the camera's sensor sits in the phone (no camera permission needed to read it). Same camera as scrcpy picks. */
    private fun sensorOrientation(ctx: Context, front: Boolean): Int? = runCatching {
        val cameras = ctx.getSystemService(CameraManager::class.java)
        val want = if (front) CameraCharacteristics.LENS_FACING_FRONT else CameraCharacteristics.LENS_FACING_BACK
        cameras.cameraIdList.asSequence()
            .map { cameras.getCameraCharacteristics(it) }
            .firstOrNull { it.get(CameraCharacteristics.LENS_FACING) == want }
            ?.get(CameraCharacteristics.SENSOR_ORIENTATION)
    }.getOrNull()
}
