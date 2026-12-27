package io.github.bclml.hopcell

import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Android's own fingerprint, face or PIN question. Answers true, false, or null when the phone has no screen lock. */
class Lock(private val activity: Activity, messenger: BinaryMessenger) {
    private val guard = activity.getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
    private var waiting: MethodChannel.Result? = null

    init {
        MethodChannel(messenger, "hopcell/lock").setMethodCallHandler { call, result ->
            if (call.method != "ask") return@setMethodCallHandler result.notImplemented()
            @Suppress("DEPRECATION") // the newer one needs another library, and asks the same question
            val question = guard.createConfirmDeviceCredentialIntent("HopCell", call.arguments as String)
            if (question == null) return@setMethodCallHandler result.success(null)
            waiting?.success(false)
            waiting = result
            activity.startActivityForResult(question, NUMBER)
        }
    }

    /** True if the answer was for this question. */
    fun answered(request: Int, result: Int): Boolean {
        if (request != NUMBER) return false
        waiting?.success(result == Activity.RESULT_OK)
        waiting = null
        return true
    }

    private companion object { const val NUMBER = 650 }
}
