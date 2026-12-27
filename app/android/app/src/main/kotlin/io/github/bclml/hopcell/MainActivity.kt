package io.github.bclml.hopcell

import android.content.Intent
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel

class MainActivity : FlutterActivity() {
    private var bluetooth: Bluetooth? = null
    private var usb: Usb? = null
    private var notices: Notices? = null
    private var place: Place? = null
    private var compass: Compass? = null
    private var lock: Lock? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        EventChannel(messenger, "hopcell/news").setStreamHandler(News)
        bluetooth = Bluetooth(this, messenger)
        usb = Usb(this, messenger)
        notices = Notices(this, messenger)
        Old(applicationContext, messenger)
        UpdateInstaller(this, messenger)
        place = Place(this, messenger)
        compass = Compass(this, messenger)
        lock = Lock(this, messenger)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        bluetooth?.stop()
        usb?.stop()
        place?.stop()
        compass?.stop()
        notices?.stop()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        notices?.opened(intent)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (lock?.answered(requestCode, resultCode) != true) super.onActivityResult(requestCode, resultCode, data)
    }

    // --- Permissions: asked when they are first needed ---
    private val asked = HashMap<Int, (Boolean) -> Unit>()
    private var number = 700

    fun allowed(p: String) = checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED

    fun ask(permissions: List<String>, then: (Boolean) -> Unit) {
        val missing = permissions.filterNot { allowed(it) }
        if (missing.isEmpty()) return then(true)
        asked[++number] = then
        requestPermissions(missing.toTypedArray(), number)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        val then = asked.remove(requestCode) ?: return
        then(grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED })
    }
}

/** Everything that happens by itself goes to the app through here. */
object News : EventChannel.StreamHandler {
    private val main = Handler(Looper.getMainLooper())
    private var out: EventChannel.EventSink? = null
    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { out = events }
    override fun onCancel(arguments: Any?) { out = null }
    fun tell(vararg what: Pair<String, Any?>) { main.post { out?.success(mapOf(*what)) } }
}
