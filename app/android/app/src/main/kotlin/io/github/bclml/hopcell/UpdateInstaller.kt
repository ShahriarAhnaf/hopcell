package io.github.bclml.hopcell

import android.app.Activity
import android.content.Intent
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** Lets Android's installer read the downloaded version, and nothing else. */
class UpdateFiles : FileProvider()

/** Opens Android's installer. Android asks the person before it installs anything. */
class UpdateInstaller(activity: Activity, messenger: BinaryMessenger) {
    init {
        MethodChannel(messenger, "hopcell/update").setMethodCallHandler { call, result ->
            if (call.method != "install") return@setMethodCallHandler result.notImplemented()
            try {
                val file = FileProvider.getUriForFile(activity, "${activity.packageName}.update", File(call.arguments as String))
                activity.startActivity(
                    Intent(Intent.ACTION_VIEW)
                        .setDataAndType(file, "application/vnd.android.package-archive")
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION),
                )
                result.success(null)
            } catch (e: Exception) {
                result.error(e.javaClass.simpleName, null, null)
            }
        }
    }
}
