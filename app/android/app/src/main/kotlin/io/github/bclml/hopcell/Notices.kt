package io.github.bclml.hopcell

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.os.Build
import android.os.IBinder
import android.provider.Settings
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.RemoteInput
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Notifications, and the one that keeps the radio connected while the app is closed. */
class Notices(private val activity: MainActivity, messenger: BinaryMessenger) {
    private val manager = activity.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    private val channel = MethodChannel(messenger, "hopcell/notices")

    init {
        live = this
        makeChannels(activity)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "show" -> {
                    show(activity, call.argument("where")!!, call.argument("title")!!, call.argument("text")!!, call.argument("kind")!!, call.argument<Boolean>("reply") == true)
                    result.success(null)
                }
                "clear" -> { clear(activity, call.arguments as String); result.success(null) }
                "opened" -> { // the message that started the app, if there was one
                    result.success(activity.intent?.getStringExtra("where"))
                    activity.intent?.removeExtra("where")
                }
                "allowed" -> result.success(allowed())
                "allow" -> if (Build.VERSION.SDK_INT >= 33) activity.ask(listOf(Manifest.permission.POST_NOTIFICATIONS)) { result.success(allowed()) } else result.success(allowed())
                "settings" -> {
                    val intent = if (Build.VERSION.SDK_INT >= 26) Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName)
                        else Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, android.net.Uri.parse("package:${activity.packageName}"))
                    activity.startActivity(intent)
                    result.success(null)
                }
                "stay" -> { stay(call.arguments as String?); result.success(null) }
                else -> result.notImplemented()
            }
        }
    }

    fun opened(intent: Intent) {
        intent.getStringExtra("where")?.let { channel.invokeMethod("open", it) }
    }

    private fun allowed() = NotificationManagerCompat.from(activity).areNotificationsEnabled()

    fun act(where: String, what: String, text: String?) = channel.invokeMethod("act", mapOf("where" to where, "do" to what, "text" to text))

    fun stop() { if (live === this) live = null; activity.stopService(Intent(activity, StayConnected::class.java)) }

    /** With a radio's name: keep running. Without: stop. */
    private fun stay(name: String?) {
        staying = name
        if (name == null) { activity.stopService(Intent(activity, StayConnected::class.java)); return }
        if (Build.VERSION.SDK_INT >= 33) activity.ask(listOf(Manifest.permission.POST_NOTIFICATIONS)) { keep() } else keep()
    }

    private fun keep() {
        val service = Intent(activity, StayConnected::class.java).putExtra("name", staying ?: return)
        try { ContextCompat.startForegroundService(activity, service) } catch (_: Exception) {} // Android refuses it when the app isn't on screen
    }

    private var staying: String? = null

    /** The phone's GPS was turned on or off: Android has to know that this service uses it. */
    fun usesPlace(yes: Boolean) {
        StayConnected.usesPlace = yes
        if (StayConnected.hasPlace != yes) keep()
    }

    companion object {
        /** The app, while it runs. */
        var live: Notices? = null

        fun show(context: Context, where: String, title: String, text: String, kind: String, reply: Boolean) {
            makeChannels(context)
            val open = Intent(context, MainActivity::class.java).putExtra("where", where).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
            val notice = NotificationCompat.Builder(context, kind)
                .setSmallIcon(R.drawable.ic_stat_notification)
                .setContentTitle(title).setContentText(text)
                .setStyle(NotificationCompat.BigTextStyle().bigText(text))
                .setCategory(if (kind == "sos") NotificationCompat.CATEGORY_ALARM else if (reply) NotificationCompat.CATEGORY_MESSAGE else NotificationCompat.CATEGORY_STATUS)
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setAutoCancel(true)
                .setPriority(if (kind == "sos") NotificationCompat.PRIORITY_MAX else NotificationCompat.PRIORITY_HIGH)
                .setContentIntent(PendingIntent.getActivity(context, where.hashCode(), open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
            if (reply) {
                notice.addAction(
                    NotificationCompat.Action.Builder(0, "Reply", press(context, where, "reply"))
                        .addRemoteInput(RemoteInput.Builder("text").setLabel("Message").build())
                        .setSemanticAction(NotificationCompat.Action.SEMANTIC_ACTION_REPLY).build(),
                )
                notice.addAction(0, "Mark as read", press(context, where, "read"))
                if (kind == "channel_messages") notice.addAction(0, "Mute channel", press(context, where, "mute"))
            }
            (context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).notify(where, if (kind == "sos") 2 else 1, notice.build()) // a later message doesn't replace an SOS
        }

        fun clear(context: Context, where: String) {
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.cancel(where, 1)
            manager.cancel(where, 2)
        }

        private fun press(context: Context, where: String, what: String): PendingIntent {
            val intent = Intent(context, NoticeButton::class.java).putExtra("where", where).putExtra("do", what)
            // Android puts the typed answer in the intent, so that one has to be changeable.
            val kind = if (what == "reply" && Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else if (what == "reply") 0 else PendingIntent.FLAG_IMMUTABLE
            return PendingIntent.getBroadcast(context, "$what $where".hashCode(), intent, PendingIntent.FLAG_UPDATE_CURRENT or kind)
        }
    }
}

fun makeChannels(context: Context) {
    if (Build.VERSION.SDK_INT < 26) return
    val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    manager.createNotificationChannel(NotificationChannel("messages", "Messages", NotificationManager.IMPORTANCE_HIGH))
    manager.createNotificationChannel(NotificationChannel("channel_messages", "Channel messages", NotificationManager.IMPORTANCE_HIGH))
    manager.createNotificationChannel(NotificationChannel("adverts", "New contacts", NotificationManager.IMPORTANCE_DEFAULT))
    manager.createNotificationChannel(NotificationChannel("low_battery", "Low battery", NotificationManager.IMPORTANCE_HIGH))
    // An SOS sounds like an alarm, so it is heard on a silenced phone too.
    manager.createNotificationChannel(NotificationChannel("sos", "SOS", NotificationManager.IMPORTANCE_HIGH).apply {
        setSound(
            RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM) ?: Settings.System.DEFAULT_NOTIFICATION_URI,
            AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build(),
        )
        enableVibration(true)
        vibrationPattern = longArrayOf(0, 800, 300, 800, 300, 800, 300, 800)
    })
    manager.createNotificationChannel(NotificationChannel("connection", "Radio connection", NotificationManager.IMPORTANCE_LOW))
}

/** A button on a notification was pressed. */
class NoticeButton : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val where = intent.getStringExtra("where") ?: return
        val what = intent.getStringExtra("do") ?: return
        val text = RemoteInput.getResultsFromIntent(intent)?.getCharSequence("text")?.toString()
        val app = Notices.live
        if (app != null) app.act(where, what, text)
        else if (what == "reply") Notices.show(context, where, "Answer not sent", "HopCell is closed. Open it and send your answer again: $text", "messages", false)
        else Notices.clear(context, where)
    }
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
        fun start(type: Int) = try { ServiceCompat.startForeground(this, 2, notice, if (Build.VERSION.SDK_INT >= 29) type else 0); true } catch (_: Exception) { false }
        val radio = ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
        // Android refuses the location part when the app isn't on screen. The radio stays connected anyway.
        hasPlace = usesPlace && start(radio or ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
        if (!hasPlace && !start(radio)) stopSelf()
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        hasPlace = false
        super.onDestroy()
    }

    companion object {
        var usesPlace = false
        var hasPlace = false
    }
}
