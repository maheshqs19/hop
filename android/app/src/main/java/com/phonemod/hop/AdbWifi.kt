package com.phonemod.hop

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.provider.Settings
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject
import java.net.Inet4Address
import java.net.NetworkInterface

/**
 * Android 11+ "Wireless debugging", which the Mac uses for the phone window and clipboard when there's no cable.
 * Unlike the old `adb tcpip 5555` it's encrypted (TLS), and it trusts the Mac because USB debugging already does.
 *
 * Android turns it off after a restart or a Wi-Fi change. The Mac grants Hop WRITE_SECURE_SETTINGS once over USB
 * (`pm grant`), so when the paired Mac asks over the encrypted link, Hop can switch it back on without the cable.
 * Android still asks once per Wi-Fi network ("Allow wireless debugging on this network?").
 */
object AdbWifi {
    private const val SETTING = "adb_wifi_enabled" // Settings.Global.ADB_WIFI_ENABLED (hidden constant)
    private const val SERVICE = "_adb-tls-connect._tcp"

    private fun canSwitch(ctx: Context) =
        ctx.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) == PackageManager.PERMISSION_GRANTED

    private fun usbDebuggingOn(ctx: Context) =
        Settings.Global.getInt(ctx.contentResolver, Settings.Global.ADB_ENABLED, 0) == 1

    private fun isOn(ctx: Context) = Settings.Global.getInt(ctx.contentResolver, SETTING, 0) == 1

    /**
     * Tells the Mac where wireless debugging listens (port 0: off or not found), and whether the Mac is on this
     * phone's hotspot, where wireless debugging can't run. With [enable] (only on the paired Mac's request), first
     * switches it on, but never if the user has turned USB debugging off.
     */
    suspend fun report(ctx: Context, enable: Boolean) {
        val hotspot = HopLink.macOnHotspot
        var on = isOn(ctx)
        if (enable && !hotspot && !on && canSwitch(ctx) && usbDebuggingOn(ctx)) {
            runCatching { Settings.Global.putInt(ctx.contentResolver, SETTING, 1) }
            // On a Wi-Fi network it hasn't been allowed on yet, Android first asks the user and only turns it on
            // once they tap Allow, so give them a moment
            on = withTimeoutOrNull(5_000L) { while (!isOn(ctx)) delay(250); true } ?: false
        }
        val port = if (hotspot || !on) null else withTimeoutOrNull(4_000L) { findPort(ctx) }
        HopLink.sendNow(JSONObject().put("t", "adb").put("port", port ?: 0).put("hotspot", hotspot))
    }

    /** The port adbd picked (it changes every time wireless debugging starts). */
    private suspend fun findPort(ctx: Context): Int {
        while (true) {
            systemProperty()?.let { return it }
            discover(ctx)?.let { return it }
            delay(500)
            if (!isOn(ctx)) return 0 // the user declined the network prompt
        }
    }

    /** Fast path: adbd publishes its port as a system property. Some phones don't let apps read it. */
    private fun systemProperty(): Int? = runCatching {
        val get = Class.forName("android.os.SystemProperties").getMethod("get", String::class.java)
        (get.invoke(null, "service.adb.tls.port") as String).toIntOrNull()?.takeIf { it > 0 }
    }.getOrNull()

    /** Otherwise find this phone's own wireless-debugging service on the local network. */
    private suspend fun discover(ctx: Context): Int? = withTimeoutOrNull(2_500) {
        val nsd = ctx.getSystemService(NsdManager::class.java)
        val mine = ownAddresses()
        val found = Channel<NsdServiceInfo>(Channel.UNLIMITED)
        val listener = object : NsdManager.DiscoveryListener {
            override fun onServiceFound(info: NsdServiceInfo) { found.trySend(info) }
            override fun onDiscoveryStarted(serviceType: String) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onServiceLost(info: NsdServiceInfo) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) { found.close() }
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
        }
        nsd.discoverServices(SERVICE, NsdManager.PROTOCOL_DNS_SD, listener)
        try {
            // Other phones on the Wi-Fi may advertise too; only ours resolves to one of this phone's addresses
            for (info in found) {
                val (host, port) = HopLink.resolve(nsd, info) ?: continue
                if (host in mine) return@withTimeoutOrNull port
            }
            null
        } catch (e: Exception) {
            null
        } finally {
            runCatching { nsd.stopServiceDiscovery(listener) }
        }
    }

    private fun ownAddresses(): Set<String> = runCatching {
        NetworkInterface.getNetworkInterfaces().toList().flatMap { i ->
            i.inetAddresses.toList().filterIsInstance<Inet4Address>().mapNotNull { it.hostAddress }
        }.toSet()
    }.getOrDefault(emptySet())
}
