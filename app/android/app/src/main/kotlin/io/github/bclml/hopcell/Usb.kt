package io.github.bclml.hopcell

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbManager
import androidx.core.content.ContextCompat
import com.hoho.android.usbserial.driver.UsbSerialDriver
import com.hoho.android.usbserial.driver.UsbSerialPort
import com.hoho.android.usbserial.driver.UsbSerialProber
import com.hoho.android.usbserial.util.SerialInputOutputManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** One radio on a USB cable. */
class Usb(private val activity: MainActivity, messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {
    private companion object { const val ANSWER = "io.github.bclml.hopcell.USB_ANSWER" }

    private val manager = activity.getSystemService(Context.USB_SERVICE) as UsbManager
    private var port: UsbSerialPort? = null
    private var reader: SerialInputOutputManager? = null
    private var asked: Pair<UsbSerialDriver, MethodChannel.Result>? = null

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val (driver, result) = asked ?: return
            asked = null
            if (manager.hasPermission(driver.device)) open(driver, result) else result.error("permission", null, null)
        }
    }

    init {
        MethodChannel(messenger, "hopcell/usb").setMethodCallHandler(this)
        ContextCompat.registerReceiver(activity, receiver, IntentFilter(ANSWER), ContextCompat.RECEIVER_NOT_EXPORTED)
    }

    fun stop() {
        close()
        activity.unregisterReceiver(receiver)
    }

    private fun drivers() = UsbSerialProber.getDefaultProber().findAllDrivers(manager)

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "list" -> result.success(drivers().map { mapOf("id" to it.device.deviceName, "name" to (it.device.productName ?: "Radio on USB")) })
            "open" -> {
                close()
                val driver = drivers().firstOrNull { it.device.deviceName == call.arguments } ?: return result.error("gone", null, null)
                if (manager.hasPermission(driver.device)) return open(driver, result)
                asked?.second?.error("replaced", null, null)
                asked = driver to result
                val answer = Intent(ANSWER).setPackage(activity.packageName)
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or if (android.os.Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
                manager.requestPermission(driver.device, PendingIntent.getBroadcast(activity, 0, answer, flags))
            }
            "send" -> try {
                val p = port ?: return result.error("closed", null, null)
                p.write(call.arguments as ByteArray, 1000)
                result.success(null)
            } catch (e: Exception) {
                result.error("write", null, null)
                lost()
            }
            "close" -> { close(); result.success(null) }
            else -> result.notImplemented()
        }
    }

    private fun open(driver: UsbSerialDriver, result: MethodChannel.Result) {
        try {
            val p = driver.ports.first()
            p.open(manager.openDevice(driver.device) ?: return result.error("refused", null, null))
            p.setParameters(115200, 8, UsbSerialPort.STOPBITS_1, UsbSerialPort.PARITY_NONE)
            // Both on together: some boards talk only with DTR on, and others restart if only one is.
            try { p.dtr = true; p.rts = true } catch (_: UnsupportedOperationException) {}
            port = p
            reader = SerialInputOutputManager(p, object : SerialInputOutputManager.Listener {
                override fun onNewData(data: ByteArray) = News.tell("what" to "usb", "bytes" to data)
                override fun onRunError(e: Exception) { activity.runOnUiThread { if (port === p) lost() } }
            }).also { it.start() }
            result.success(null)
        } catch (e: Exception) {
            close()
            result.error(e.javaClass.simpleName, null, null)
        }
    }

    private fun lost() {
        close()
        News.tell("what" to "usbLost")
    }

    private fun close() {
        reader?.listener = null
        reader?.stop()
        reader = null
        try { port?.close() } catch (_: Exception) {}
        port = null
    }
}
