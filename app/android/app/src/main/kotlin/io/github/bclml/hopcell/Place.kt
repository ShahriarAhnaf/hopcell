package io.github.bclml.hopcell

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Where the phone is, for an SOS. Read only when the emergency button is used, never in between. */
class Place(private val activity: MainActivity, messenger: BinaryMessenger) {
    private val main = Handler(Looper.getMainLooper())
    private val phone = activity.getSystemService(Context.LOCATION_SERVICE) as LocationManager

    init {
        MethodChannel(messenger, "hopcell/place").setMethodCallHandler { call, result ->
            when (call.method) {
                "known" -> result.success(if (allowed()) known() else null)
                "find" -> activity.ask(listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)) {
                    if (allowed()) find { result.success(it) } else result.success(null) // the person may allow only a rough place
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun allowed() = activity.allowed(Manifest.permission.ACCESS_FINE_LOCATION) || activity.allowed(Manifest.permission.ACCESS_COARSE_LOCATION)

    private fun words(l: Location) = mapOf("lat" to l.latitude, "lon" to l.longitude, "metres" to l.accuracy.toDouble(), "minutes" to age(l) / 60e9)

    private fun age(l: Location) = SystemClock.elapsedRealtimeNanos() - l.elapsedRealtimeNanos

    /** The newest place the phone has, however old. The app doesn't send old ones. */
    @SuppressLint("MissingPermission")
    private fun known(): Map<String, Double>? = phone.allProviders
        .mapNotNull { try { phone.getLastKnownLocation(it) } catch (e: Exception) { null } }
        .minByOrNull { age(it) }?.let { words(it) }

    /** The first place within 50 m, or the best one after 45 seconds. */
    @SuppressLint("MissingPermission")
    private fun find(then: (Map<String, Double>?) -> Unit) {
        var best: Location? = null
        var done = false
        lateinit var listener: LocationListener
        fun end() {
            if (done) return
            done = true
            main.removeCallbacksAndMessages(listener)
            try { phone.removeUpdates(listener) } catch (e: Exception) { }
            then(best?.let { words(it) })
        }
        listener = object : LocationListener {
            override fun onLocationChanged(l: Location) {
                if (age(l) >= 15 * 60_000_000_000L) return // some phones first repeat an old one
                if (best == null || l.accuracy < best!!.accuracy) best = l
                if (l.accuracy <= 50) end()
            }
            // Older phones call these, and stop the app if they are missing.
            override fun onProviderEnabled(provider: String) {}
            override fun onProviderDisabled(provider: String) {}
            @Deprecated("Only called on older phones")
            override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
        }
        var asked = 0
        for (p in phone.allProviders) {
            if (p == LocationManager.PASSIVE_PROVIDER) continue
            try {
                if (!phone.isProviderEnabled(p)) continue
                phone.requestLocationUpdates(p, 1000L, 0f, listener, Looper.getMainLooper())
                asked++
            } catch (e: Exception) { }
        }
        if (asked == 0) end() else main.postAtTime({ end() }, listener, SystemClock.uptimeMillis() + 45_000)
    }
}
