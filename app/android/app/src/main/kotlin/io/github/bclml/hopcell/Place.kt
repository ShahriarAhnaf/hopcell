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

/** Where the phone is: for an SOS, and again and again for a radio without its own GPS, a trail or a shared location. */
class Place(private val activity: MainActivity, messenger: BinaryMessenger) {
    private val main = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(messenger, "hopcell/place")
    private val both = listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
    private val phone = activity.getSystemService(Context.LOCATION_SERVICE) as LocationManager

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "known" -> result.success(if (allowed()) known(call.arguments as Int) else null)
                "allow" -> activity.ask(both) { result.success(allowed()) }
                "watch" -> { // never asks: this can happen with the app closed
                    val how = call.arguments as List<*>
                    if (allowed()) watch(how[0] as Int, how[1] as Int)
                    result.success(allowed())
                }
                "stop" -> {
                    stop()
                    if (call.arguments == true) Notices.live?.usesPlace(false) // turned off, not only disconnected
                    result.success(null)
                }
                "find" -> activity.ask(both) {
                    if (allowed()) find(call.arguments as Int) { result.success(it) } else result.success(null) // the person may allow only a rough place
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun allowed() = activity.allowed(Manifest.permission.ACCESS_FINE_LOCATION) || activity.allowed(Manifest.permission.ACCESS_COARSE_LOCATION)

    private fun words(l: Location) = mapOf("lat" to l.latitude, "lon" to l.longitude, "metres" to l.accuracy.toDouble(), "minutes" to age(l) / 60e9)

    private fun age(l: Location) = SystemClock.elapsedRealtimeNanos() - l.elapsedRealtimeNanos

    private fun recent(l: Location) = age(l) < 15 * 60_000_000_000L

    /** The newest recent place that is exact enough, or else the newest, however old. The app doesn't send old ones. */
    @SuppressLint("MissingPermission")
    private fun known(metres: Int): Map<String, Double>? {
        val all = phone.allProviders.mapNotNull { try { phone.getLastKnownLocation(it) } catch (e: Exception) { null } }.sortedBy { age(it) }
        return (all.firstOrNull { recent(it) && it.accuracy <= metres } ?: all.firstOrNull())?.let { words(it) }
    }

    // --- Every so many seconds, while something follows the phone ---
    private var beat: LocationListener? = null
    private var limit = 50
    private var every = 300
    private var looking = false
    private var looked = 0L

    /** Android wakes the phone for this. It then looks for a moment if that place isn't exact enough. */
    @SuppressLint("MissingPermission")
    private fun watch(metres: Int, seconds: Int) {
        val exacter = metres < limit
        limit = metres
        if (seconds != every) {
            every = seconds
            stop()
        }
        Notices.live?.usesPlace(true)
        if (beat == null) {
            val b = object : LocationListener {
                override fun onLocationChanged(l: Location) = look(l)
                override fun onProviderEnabled(provider: String) {}
                override fun onProviderDisabled(provider: String) {}
                @Deprecated("Only called on older phones")
                override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
            }
            beat = b
            for (p in phone.allProviders) {
                if (p != LocationManager.PASSIVE_PROVIDER) try { phone.requestLocationUpdates(p, every * 1000L, 0f, b, Looper.getMainLooper()) } catch (e: Exception) { }
            }
            looked = 0
            look(null)
        } else if (exacter) {
            looked = 0
            look(null)
        }
    }

    private fun look(l: Location?) {
        if (beat == null) return
        if (l != null && recent(l) && l.accuracy <= limit) {
            looked = SystemClock.elapsedRealtime()
            tell(words(l))
        } else if (!looking && (looked == 0L || SystemClock.elapsedRealtime() - looked > 240_000)) {
            looking = true
            looked = SystemClock.elapsedRealtime()
            find(limit) {
                looking = false
                if (it != null) tell(it)
            }
        }
    }

    private fun tell(where: Map<String, Double>) { if (beat != null) channel.invokeMethod("here", where) }

    fun stop() {
        beat?.let { try { phone.removeUpdates(it) } catch (e: Exception) { } }
        beat = null
    }

    /** The first place within this many metres, or the best one after 45 seconds. */
    @SuppressLint("MissingPermission")
    private fun find(metres: Int, then: (Map<String, Double>?) -> Unit) {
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
                if (!recent(l)) return // some phones first repeat an old one
                if (best == null || l.accuracy < best!!.accuracy) best = l
                if (l.accuracy <= metres) end()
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
