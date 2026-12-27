package io.github.bclml.hopcell

import android.content.Context
import android.hardware.GeomagneticField
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.view.Surface
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Which way the top of the phone points, in degrees from true north. Only while the compass is on screen. */
class Compass(private val activity: MainActivity, messenger: BinaryMessenger) : SensorEventListener {
    private val channel = MethodChannel(messenger, "hopcell/compass")
    private val sensors = activity.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private var east = 0f // how far magnetic north is from true north here
    private var told = 0L

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    val at = call.arguments as List<*>
                    east = GeomagneticField((at[0] as Double).toFloat(), (at[1] as Double).toFloat(), 0f, System.currentTimeMillis()).declination
                    val s = sensors.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
                    result.success(s != null && sensors.registerListener(this, s, SensorManager.SENSOR_DELAY_UI))
                }
                "stop" -> {
                    stop()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun stop() = sensors.unregisterListener(this)

    override fun onSensorChanged(e: SensorEvent) {
        if (e.timestamp - told < 100_000_000L) return // ten times a second is enough
        told = e.timestamp
        val m = FloatArray(9)
        val turned = FloatArray(3)
        SensorManager.getRotationMatrixFromVector(m, e.values)
        SensorManager.getOrientation(m, turned)
        @Suppress("DEPRECATION")
        val screen = when (activity.windowManager.defaultDisplay.rotation) {
            Surface.ROTATION_90 -> 90
            Surface.ROTATION_180 -> 180
            Surface.ROTATION_270 -> 270
            else -> 0
        }
        channel.invokeMethod("facing", (Math.toDegrees(turned[0].toDouble()) + east + screen + 720) % 360)
    }

    override fun onAccuracyChanged(s: Sensor?, accuracy: Int) {}
}
