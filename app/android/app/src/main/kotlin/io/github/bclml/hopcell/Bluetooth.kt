package io.github.bclml.hopcell

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.BluetoothStatusCodes
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelUuid
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

/**
 * One radio over Bluetooth. The service is the one in MeshCore's companion protocol; HopCell radios
 * use it too. Everything here runs on the main thread.
 */
@SuppressLint("MissingPermission") // asked for before each of the first steps
class Bluetooth(private val activity: MainActivity, messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {
    private companion object {
        val SERVICE: UUID = UUID.fromString("6e400001-b5a3-f393-e0a9-e50e24dcca9e")
        val TO_RADIO: UUID = UUID.fromString("6e400002-b5a3-f393-e0a9-e50e24dcca9e")
        val FROM_RADIO: UUID = UUID.fromString("6e400003-b5a3-f393-e0a9-e50e24dcca9e")
        val NOTIFY: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
        val NOT_PAIRED = setOf(5, 8, 15, 137) // how phones say that the radio wants its code first
    }

    private val main = Handler(Looper.getMainLooper())
    private val adapter: BluetoothAdapter? = (activity.getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager).adapter
    private val permissions = if (Build.VERSION.SDK_INT >= 31) listOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT) else listOf(Manifest.permission.ACCESS_FINE_LOCATION)

    private var gatt: BluetoothGatt? = null
    private var toRadio: BluetoothGattCharacteristic? = null
    private var connecting: MethodChannel.Result? = null
    private var triesLeft = 0
    private var ready = false
    private var pairing = false
    private val waiting = ArrayDeque<Pair<ByteArray, MethodChannel.Result>>()
    private var writing: MethodChannel.Result? = null

    init { MethodChannel(messenger, "hopcell/bluetooth").setMethodCallHandler(this) }

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == BluetoothAdapter.ACTION_STATE_CHANGED) {
                val now = intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, 0)
                if (now == BluetoothAdapter.STATE_ON || now == BluetoothAdapter.STATE_OFF) News.tell("what" to "power", "on" to (now == BluetoothAdapter.STATE_ON))
                if (now == BluetoothAdapter.STATE_OFF) { looking = false; over("off") }
            } else if (intent.action == BluetoothDevice.ACTION_BOND_STATE_CHANGED) {
                @Suppress("DEPRECATION") val device: BluetoothDevice? = intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE)
                val g = gatt ?: return
                if (!pairing || device?.address != g.device.address) return
                when (intent.getIntExtra(BluetoothDevice.EXTRA_BOND_STATE, 0)) {
                    BluetoothDevice.BOND_BONDED -> { pairing = false; main.postDelayed({ if (gatt === g) listen(g) }, 300) }
                    BluetoothDevice.BOND_NONE -> over("pairing")
                }
            }
        }
    }

    init {
        val both = IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED).apply { addAction(BluetoothDevice.ACTION_BOND_STATE_CHANGED) }
        ContextCompat.registerReceiver(activity, receiver, both, ContextCompat.RECEIVER_EXPORTED) // both come from Android itself
    }

    fun stop() {
        stopLooking()
        over("closed")
        activity.unregisterReceiver(receiver)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "power" -> result.success(adapter?.isEnabled == true)
            "turnOn" -> activity.ask(permissions) { yes ->
                if (!yes) return@ask result.error("permission", null, null)
                activity.startActivity(Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE))
                result.success(null)
            }
            "look" -> activity.ask(permissions) { yes ->
                when {
                    !yes -> result.error("permission", null, null)
                    adapter?.isEnabled != true -> result.error("off", null, null)
                    else -> { look(); result.success(null) }
                }
            }
            "stopLooking" -> { stopLooking(); result.success(null) }
            "connect" -> activity.ask(permissions) { yes ->
                over("replaced")
                if (!yes) return@ask result.error("permission", null, null)
                if (adapter?.isEnabled != true) return@ask result.error("off", null, null)
                connecting = result
                triesLeft = 3
                open(adapter.getRemoteDevice(call.arguments as String))
            }
            "send" -> if (!ready) result.error("closed", null, null) else { waiting.add(call.arguments as ByteArray to result); next() }
            "hurry" -> {
                gatt?.requestConnectionPriority(if (call.arguments == true) BluetoothGatt.CONNECTION_PRIORITY_HIGH else BluetoothGatt.CONNECTION_PRIORITY_BALANCED)
                result.success(null)
            }
            "disconnect" -> { over("closed"); result.success(null) }
            else -> result.notImplemented()
        }
    }

    // --- Looking ---
    private var looking = false
    private val found = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, r: ScanResult) {
            News.tell("what" to "found", "address" to r.device.address, "name" to (r.scanRecord?.deviceName ?: r.device.name ?: ""), "rssi" to r.rssi)
        }
    }

    private fun look() {
        if (looking) return
        looking = true
        adapter?.bluetoothLeScanner?.startScan(
            listOf(ScanFilter.Builder().setServiceUuid(ParcelUuid(SERVICE)).build()),
            ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(),
            found,
        )
    }

    private fun stopLooking() {
        if (!looking) return
        looking = false
        try { adapter?.bluetoothLeScanner?.stopScan(found) } catch (_: Exception) {}
    }

    // --- Connecting ---
    private fun open(device: BluetoothDevice) {
        stopLooking() // many phones can't do both
        triesLeft--
        gatt = device.connectGatt(activity, false, callback, BluetoothDevice.TRANSPORT_LE)
        if (gatt == null) over("refused")
    }

    /** Ends the connection, or the try to make one. */
    private fun over(why: String) {
        val g = gatt
        gatt = null
        toRadio = null
        pairing = false
        g?.disconnect()
        g?.close()
        val was = ready
        ready = false
        connecting?.error(why, null, null)
        connecting = null
        writing?.error("closed", null, null)
        writing = null
        waiting.forEach { it.second.error("closed", null, null) }
        waiting.clear()
        if (was) News.tell("what" to "lost", "why" to why)
    }

    private fun listen(g: BluetoothGatt) {
        val service = g.getService(SERVICE)
        val from = service?.getCharacteristic(FROM_RADIO)
        val switch = from?.getDescriptor(NOTIFY)
        toRadio = service?.getCharacteristic(TO_RADIO)
        if (from == null || switch == null || toRadio == null) return over("notARadio")
        g.setCharacteristicNotification(from, true)
        val ok = if (Build.VERSION.SDK_INT >= 33) {
            g.writeDescriptor(switch, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE) == BluetoothStatusCodes.SUCCESS
        } else {
            @Suppress("DEPRECATION")
            switch.value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
            @Suppress("DEPRECATION")
            g.writeDescriptor(switch)
        }
        if (!ok) over("busy")
    }

    /** The radio wants its 6-digit code. Android shows the question. */
    private fun pair(g: BluetoothGatt) {
        pairing = true
        when (g.device.bondState) {
            BluetoothDevice.BOND_BONDED -> { pairing = false; over("pairing") } // paired, but the radio has forgotten it
            BluetoothDevice.BOND_NONE -> if (!g.device.createBond()) over("pairing")
        }
    }

    private fun next() {
        if (writing != null) return
        val g = gatt ?: return
        val to = toRadio ?: return
        val (bytes, result) = waiting.removeFirstOrNull() ?: return
        writing = result
        val how = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
        val ok = if (Build.VERSION.SDK_INT >= 33) {
            g.writeCharacteristic(to, bytes, how) == BluetoothStatusCodes.SUCCESS
        } else {
            to.writeType = how
            @Suppress("DEPRECATION")
            to.value = bytes
            @Suppress("DEPRECATION")
            g.writeCharacteristic(to)
        }
        if (!ok) { writing = null; result.error("busy", null, null); next() }
    }

    /** Android calls these on its own threads, also for connections that are already over. */
    private val callback = object : BluetoothGattCallback() {
        private fun now(g: BluetoothGatt, f: () -> Unit) { main.post { if (gatt === g) f() } }

        override fun onConnectionStateChange(g: BluetoothGatt, status: Int, state: Int) = now(g) {
            if (state == BluetoothProfile.STATE_CONNECTED && status == BluetoothGatt.GATT_SUCCESS) {
                if (!g.requestMtu(512)) g.discoverServices()
            } else if (state == BluetoothProfile.STATE_DISCONNECTED || status != BluetoothGatt.GATT_SUCCESS) {
                if (connecting != null && triesLeft > 0 && !pairing) { // a first try often fails for no reason
                    gatt = null
                    g.close()
                    val result = connecting
                    main.postDelayed({ if (connecting === result && gatt == null) open(g.device) }, 600)
                } else over(if (pairing) "pairing" else "lost$status")
            }
        }

        private var discovered: BluetoothGatt? = null
        override fun onMtuChanged(g: BluetoothGatt, mtu: Int, status: Int) = now(g) {
            if (discovered === g) return@now
            discovered = g
            if (!g.discoverServices()) over("services")
        }

        override fun onServicesDiscovered(g: BluetoothGatt, status: Int) = now(g) {
            if (status == BluetoothGatt.GATT_SUCCESS) listen(g) else over("services$status")
        }

        override fun onDescriptorWrite(g: BluetoothGatt, d: BluetoothGattDescriptor, status: Int) = now(g) {
            if (status == BluetoothGatt.GATT_SUCCESS) {
                ready = true
                connecting?.success(null)
                connecting = null
            } else if (status in NOT_PAIRED) pair(g) else over("listen$status")
        }

        override fun onCharacteristicWrite(g: BluetoothGatt, c: BluetoothGattCharacteristic, status: Int) = now(g) {
            val r = writing
            writing = null
            if (status == BluetoothGatt.GATT_SUCCESS) r?.success(null) else r?.error("write$status", null, null)
            next()
        }

        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic, value: ByteArray) = now(g) { News.tell("what" to "frame", "bytes" to value) }

        @Deprecated("Android 12 and older call this one")
        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic) {
            @Suppress("DEPRECATION") val value = c.value?.copyOf() ?: return
            if (Build.VERSION.SDK_INT < 33) now(g) { News.tell("what" to "frame", "bytes" to value) }
        }
    }
}
