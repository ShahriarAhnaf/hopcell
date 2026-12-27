package io.github.bclml.hopcell

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread

/** Reads what versions up to 1.0.1 kept on the phone. It changes nothing there. */
class Old(private val context: Context, messenger: BinaryMessenger) {
    private val main = Handler(Looper.getMainLooper())
    private val lists = Regex("(app_settings|channels|contacts|discovered_contacts|contact_unread_count|messages_|channel_messages_).*")

    init {
        MethodChannel(messenger, "hopcell/old").setMethodCallHandler { call, result ->
            thread {
                val answer = runCatching {
                    when (call.method) {
                        "settings" -> settings()
                        "keys" -> rows("SELECT key FROM history_keys").filter { lists.matches(it) }
                        "entries" -> rows("SELECT value FROM history_entries WHERE key = ? ORDER BY position", call.arguments as String)
                        else -> null
                    }
                }
                main.post { answer.fold({ result.success(it) }, { result.error("old", it.javaClass.simpleName, null) }) }
            }
        }
    }

    private fun settings(): Map<String, String> =
        context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE).all.entries
            .mapNotNull { (k, v) -> k.removePrefix("flutter.").let { if (v is String && lists.matches(it)) it to v else null } }.toMap()

    private fun rows(ask: String, vararg about: String): List<String> {
        val file = File(context.filesDir, "history_v1.db")
        if (!file.exists()) return emptyList()
        return SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READWRITE or SQLiteDatabase.NO_LOCALIZED_COLLATORS).use { db ->
            db.rawQuery(ask, about).use { c -> buildList { while (c.moveToNext()) add(c.getString(0)) } }
        }
    }
}
