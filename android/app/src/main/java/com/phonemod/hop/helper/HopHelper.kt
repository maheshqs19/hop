package com.phonemod.hop.helper

import android.annotation.SuppressLint
import android.content.AttributionSource
import android.content.ClipboardManager
import android.content.Context
import android.content.ContextWrapper
import android.os.Handler
import android.os.Looper
import java.io.File
import java.lang.reflect.Proxy
import java.util.concurrent.Executor

/**
 * The Hop helper: a tiny background program the Mac starts on the phone over adb (USB or wireless debugging),
 * running as Android's "shell" user, the same way scrcpy's server and Shizuku run. It gives Hop two things an
 * ordinary app isn't allowed to do:
 *  - switch the phone's hotspot on and off, with internet sharing (for "Ask Phone for Hotspot", zero taps), and
 *  - see clipboard changes in the background, text and images, so they reach the Mac without tapping anything.
 *
 * It only talks to the Hop app: it reads commands from Hop's own folder and answers with a broadcast that only
 * senders holding a system permission (the shell does, apps can't) may send to Hop. It stops when the phone
 * restarts; the Mac starts it again the next time it can.
 *
 * Started with:
 *   CLASSPATH=<Hop's APK> app_process /system/bin --nice-name=hop-helper com.phonemod.hop.helper.HopHelper <folder>
 */
object HopHelper {
    private const val PKG = "com.phonemod.hop"
    private const val SHELL_UID = 2000
    private const val TETHERING_WIFI = 0
    private lateinit var dir: File
    private lateinit var handler: Handler
    private var lastClip = ""

    @JvmStatic
    fun main(args: Array<String>) {
        dir = File(args.getOrNull(0) ?: "/sdcard/Android/data/$PKG/files/helper").apply { mkdirs() }
        Looper.prepareMainLooper()
        handler = Handler(Looper.getMainLooper())
        SystemContext.setUp()
        watchClipboard()
        pollCommands()
        broadcast("hello")
        Looper.loop()
    }

    // MARK: commands from the Hop app

    /// The app leaves a one-line command file in its own folder ("hotspot-on", "hotspot-off"); checked every second.
    /// While the phone sleeps nothing runs at all, so this costs nothing; the app keeps the phone awake for the moment
    /// it needs an answer.
    private fun pollCommands() {
        val f = File(dir, "cmd")
        if (f.exists()) {
            val cmd = runCatching { f.readText().trim() }.getOrDefault("")
            f.delete()
            if (cmd.isNotEmpty()) broadcast("ack", "cmd" to cmd) // the app knows straight away the helper is here
            when (cmd) {
                "hotspot-on" -> broadcast("hotspot", "result" to Tethering.set(true).toString())
                "hotspot-off" -> broadcast("hotspot", "result" to Tethering.set(false).toString())
                "ping" -> broadcast("hello")
            }
        }
        handler.postDelayed(::pollCommands, 1_000)
    }

    // MARK: clipboard

    private fun watchClipboard() {
        val cm = runCatching { SystemContext.fake.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager }.getOrNull() ?: return
        cm.addPrimaryClipChangedListener {
            runCatching {
                val clip = cm.primaryClip ?: return@runCatching
                if (clip.itemCount == 0) return@runCatching
                val label = clip.description?.label?.toString().orEmpty()
                // Copied from the Mac (Hop put it there): don't send it straight back
                if (label in setOf("Hop", "From Mac", "Image from Mac")) return@runCatching
                // Passwords: apps mark them sensitive; they never leave the phone
                if (clip.description?.extras?.getBoolean("android.content.extra.IS_SENSITIVE") == true) return@runCatching
                val item = clip.getItemAt(0)
                val uri = item.uri
                val mime = if (uri != null) clip.description?.let { d -> (0 until d.mimeTypeCount).map { d.getMimeType(it) }.firstOrNull { it.startsWith("image/") } } else null
                if (uri != null && mime != null) {
                    // An image: copy it into Hop's folder for the app to send
                    val ext = mime.substringAfter('/').filter { it.isLetterOrDigit() }.take(5).ifEmpty { "png" }
                    val out = File(dir, "clip-${System.currentTimeMillis()}.$ext")
                    if (readUri(uri.toString(), out)) {
                        dir.listFiles()?.filter { it.name.startsWith("clip-") && it != out }?.forEach { it.delete() }
                        broadcast("clip-image", "path" to out.path, "mime" to mime)
                    }
                } else {
                    val text = item.coerceToText(SystemContext.fake)?.toString().orEmpty()
                    if (text.isNotEmpty() && text != lastClip && text.length < 100_000) {
                        lastClip = text
                        broadcast("clip-text", "text" to text)
                    }
                }
            }
        }
    }

    /// Reads a content URI as the shell (the clipboard lets whoever reads the clip read its image).
    private fun readUri(uri: String, out: File): Boolean = runCatching {
        val p = ProcessBuilder("content", "read", "--uri", uri).redirectErrorStream(false).start()
        out.outputStream().use { p.inputStream.copyTo(it) }
        p.waitFor()
        out.length() > 0
    }.getOrDefault(false)

    // MARK: talking to the app

    /// A broadcast only the shell or the system can send to Hop (its receiver requires the DUMP permission).
    private fun broadcast(event: String, vararg extras: Pair<String, String>) {
        val cmd = mutableListOf("am", "broadcast", "-n", "$PKG/.HelperReceiver", "--es", "event", event)
        extras.forEach { (k, v) -> cmd += listOf("--es", k, v) }
        runCatching { ProcessBuilder(cmd).redirectErrorStream(true).start().apply { inputStream.readBytes(); waitFor() } }
    }

    // MARK: system context

    /// A context for the system services, presenting itself as the shell (like scrcpy's FakeContext).
    /// BlockedPrivateApi is an app-side rule: this code runs under app_process as the shell, where it doesn't apply.
    @SuppressLint("PrivateApi", "DiscouragedPrivateApi", "BlockedPrivateApi")
    private object SystemContext {
        lateinit var fake: Context

        fun setUp() {
            val at = Class.forName("android.app.ActivityThread")
            val thread = at.getDeclaredConstructor().apply { isAccessible = true }.newInstance()
            at.getDeclaredField("sCurrentActivityThread").apply { isAccessible = true }.set(null, thread)
            at.getDeclaredField("mSystemThread").apply { isAccessible = true }.setBoolean(thread, true)
            runCatching {
                val cc = Class.forName("android.app.ConfigurationController")
                val ati = Class.forName("android.app.ActivityThreadInternal")
                val controller = cc.getDeclaredConstructor(ati).apply { isAccessible = true }.newInstance(thread)
                at.getDeclaredField("mConfigurationController").apply { isAccessible = true }.set(thread, controller)
            }
            val system = at.getDeclaredMethod("getSystemContext").apply { isAccessible = true }.invoke(thread) as Context
            fake = ShellContext(system)
        }
    }

    private class ShellContext(base: Context) : ContextWrapper(base) {
        override fun getPackageName() = "com.android.shell"
        override fun getOpPackageName() = "com.android.shell"
        override fun getAttributionSource(): AttributionSource =
            AttributionSource.Builder(SHELL_UID).setPackageName("com.android.shell").build()
        override fun getApplicationContext(): Context = this

        /// Services remember the context they were made with; point them at this one so they act as the shell.
        override fun getSystemService(name: String): Any? {
            val service = super.getSystemService(name) ?: return null
            if (name == Context.CLIPBOARD_SERVICE || name == "tethering") {
                runCatching {
                    var c: Class<*>? = service.javaClass
                    while (c != null) {
                        val f = runCatching { c.getDeclaredField("mContext") }.getOrNull()
                        if (f != null) { f.isAccessible = true; f.set(service, this); break }
                        c = c.superclass
                    }
                }
            }
            return service
        }
    }

    // MARK: hotspot

    /// Turns Wi-Fi tethering (the phone's hotspot, with internet sharing) on or off through Android's tethering
    /// service, as the shell, which is allowed to (TETHER_PRIVILEGED). Uses the hotspot name and password set on the
    /// phone. Returns 0 on success, otherwise an Android tethering error code (or -1).
    @SuppressLint("PrivateApi")
    private object Tethering {
        fun set(on: Boolean): Int = runCatching {
            val tm = SystemContext.fake.getSystemService("tethering") ?: return -1
            if (!on) {
                tm.javaClass.getMethod("stopTethering", Int::class.javaPrimitiveType).invoke(tm, TETHERING_WIFI)
                return 0
            }
            val builderClass = Class.forName("android.net.TetheringManager\$TetheringRequest\$Builder")
            val builder = builderClass.getConstructor(Int::class.javaPrimitiveType).newInstance(TETHERING_WIFI)
            // No carrier entitlement screen (the shell may skip it), and no extra UI
            runCatching { builderClass.getMethod("setExemptFromEntitlementCheck", Boolean::class.javaPrimitiveType).invoke(builder, true) }
            runCatching { builderClass.getMethod("setShouldShowEntitlementUi", Boolean::class.javaPrimitiveType).invoke(builder, false) }
            val request = builderClass.getMethod("build").invoke(builder)
            val callbackClass = Class.forName("android.net.TetheringManager\$StartTetheringCallback")
            var result = -1
            val done = Object()
            val callback = Proxy.newProxyInstance(callbackClass.classLoader, arrayOf(callbackClass)) { proxy, method, args ->
                when (method.name) {
                    "onTetheringStarted" -> { result = 0; synchronized(done) { done.notifyAll() } }
                    "onTetheringFailed" -> { result = (args?.getOrNull(0) as? Int) ?: -1; synchronized(done) { done.notifyAll() } }
                    "hashCode" -> return@newProxyInstance System.identityHashCode(proxy)
                    "equals" -> return@newProxyInstance proxy === args?.getOrNull(0)
                    "toString" -> return@newProxyInstance "HopTetheringCallback"
                }
                null
            }
            // startTethering(TetheringRequest, Executor, StartTetheringCallback); not the old (int, ...) one
            val start = tm.javaClass.methods.first {
                it.name == "startTethering" && it.parameterTypes.size == 3 && it.parameterTypes[0].name.endsWith("TetheringRequest")
            }
            // The answer comes on another thread; wait up to 10 s for it
            synchronized(done) {
                start.invoke(tm, request, Executor { it.run() }, callback)
                if (result == -1) done.wait(10_000)
            }
            result
        }.getOrDefault(-1)
    }
}
