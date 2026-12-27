package io.github.bclml.hopcell

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Notifications for new messages, and the one that keeps the radio connected while the app is closed. */
class Notices(private val activity: MainActivity, messenger: BinaryMessenger) {
    private val manager = activity.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    private val channel = MethodChannel(messenger, "hopcell/notices")

    init {
        makeChannels(activity)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "show" -> {
                    show(call.argument("where")!!, call.argument("title")!!, call.argument("text")!!)
                    result.success(null)
                }
                "clear" -> { manager.cancel(call.arguments as String, 1); result.success(null) }
                "opened" -> { // the message that started the app, if there was one
                    result.success(activity.intent?.getStringExtra("where"))
                    activity.intent?.removeExtra("where")
                }
                "stay" -> { stay(call.arguments as String?); result.success(null) }
                else -> result.notImplemented()
            }
        }
    }

    fun opened(intent: Intent) {
        intent.getStringExtra("where")?.let { channel.invokeMethod("open", it) }
    }

    fun stop() { activity.stopService(Intent(activity, StayConnected::class.java)) }

    private fun show(where: String, title: String, text: String) {
        val open = Intent(activity, MainActivity::class.java).putExtra("where", where).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        manager.notify(
            where, 1,
            NotificationCompat.Builder(activity, "messages")
                .setSmallIcon(R.drawable.ic_stat_notification)
                .setContentTitle(title).setContentText(text)
                .setStyle(NotificationCompat.BigTextStyle().bigText(text))
                .setCategory(NotificationCompat.CATEGORY_MESSAGE)
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setAutoCancel(true)
                .setContentIntent(PendingIntent.getActivity(activity, where.hashCode(), open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
                .build(),
        )
    }

    /** With a radio's name: keep running. Without: stop. */
    private fun stay(name: String?) {
        val service = Intent(activity, StayConnected::class.java).putExtra("name", name)
        if (name == null) { activity.stopService(service); return }
        val start = { try { ContextCompat.startForegroundService(activity, service) } catch (_: Exception) {} } // Android refuses it when the app isn't on screen
        if (Build.VERSION.SDK_INT >= 33) activity.ask(listOf(Manifest.permission.POST_NOTIFICATIONS)) { start() } else start()
    }
}

fun makeChannels(context: Context) {
    if (Build.VERSION.SDK_INT < 26) return
    val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    manager.createNotificationChannel(NotificationChannel("messages", "Messages", NotificationManager.IMPORTANCE_HIGH))
    manager.createNotificationChannel(NotificationChannel("connection", "Radio connection", NotificationManager.IMPORTANCE_LOW))
}

/** While this runs, Android doesn't stop the app, so messages keep arriving. */
class StayConnected : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        makeChannels(this)
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val notice: Notification = NotificationCompat.Builder(this, "connection")
            .setSmallIcon(R.drawable.ic_stat_notification)
            .setContentTitle("HopCell")
            .setContentText(intent?.getStringExtra("name")?.let { "Keeping $it connected" } ?: "Keeping your radio connected")
            .setOngoing(true).setContentIntent(open).build()
        try {
            ServiceCompat.startForeground(this, 2, notice, if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE else 0)
        } catch (_: Exception) {
            stopSelf()
        }
        return START_NOT_STICKY
    }
}
