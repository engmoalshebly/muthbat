package com.muthbat.muthbat

import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.IOException

// local_auth requires a FragmentActivity to host BiometricPrompt.
class MainActivity : FlutterFragmentActivity() {
    private var pendingSave: MethodChannel.Result? = null
    private var pendingBytes: ByteArray? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Financial data: block screenshots/screen recording and hide content in
        // the recents switcher on release builds. Statements are shared as PDFs.
        val debuggable = applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0
        if (!debuggable) {
            window.setFlags(
                WindowManager.LayoutParams.FLAG_SECURE,
                WindowManager.LayoutParams.FLAG_SECURE,
            )
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // The installed package's own version, so the app never reports a
        // number kept by hand in its code.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, APP_INFO_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "getBuildInfo") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                try {
                    @Suppress("DEPRECATION")
                    val info = packageManager.getPackageInfo(packageName, 0)
                    @Suppress("DEPRECATION")
                    val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        info.longVersionCode
                    } else {
                        info.versionCode.toLong()
                    }
                    result.success(
                        mapOf(
                            "versionName" to (info.versionName ?: ""),
                            "versionCode" to versionCode,
                        ),
                    )
                } catch (e: Exception) {
                    result.error("unavailable", e.message, null)
                }
            }
        // Saves a file where the user picks in the system "save to" screen
        // (Downloads, Drive, ...). Answers the saved file's name, null when
        // the user backs out, and an error only when the write itself failed,
        // so the app never claims a file was saved when it was not.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SAVE_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "saveDocument") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (pendingSave != null) {
                    result.error("busy", "Another save is already open.", null)
                    return@setMethodCallHandler
                }
                val name = call.argument<String>("name")
                val mimeType = call.argument<String>("mimeType")
                val bytes = call.argument<ByteArray>("bytes")
                if (name.isNullOrBlank() || mimeType.isNullOrBlank() || bytes == null) {
                    result.error("bad_args", "name, mimeType and bytes are required.", null)
                    return@setMethodCallHandler
                }
                val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = mimeType
                    putExtra(Intent.EXTRA_TITLE, name)
                }
                pendingSave = result
                pendingBytes = bytes
                try {
                    @Suppress("DEPRECATION")
                    startActivityForResult(intent, SAVE_REQUEST)
                } catch (e: ActivityNotFoundException) {
                    pendingSave = null
                    pendingBytes = null
                    result.error("no_picker", e.message, null)
                }
            }
    }

    @Deprecated("Needed for the document picker result")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != SAVE_REQUEST) {
            @Suppress("DEPRECATION")
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val result = pendingSave ?: return
        val bytes = pendingBytes
        pendingSave = null
        pendingBytes = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null || bytes == null) {
            result.success(null)
            return
        }
        Thread {
            try {
                val stream = contentResolver.openOutputStream(uri, "wt")
                    ?: throw IOException("The chosen location cannot be written.")
                stream.use { it.write(bytes) }
                val savedName = displayName(uri) ?: ""
                runOnUiThread { result.success(savedName) }
            } catch (e: Exception) {
                // Do not leave an empty file behind.
                try {
                    DocumentsContract.deleteDocument(contentResolver, uri)
                } catch (_: Exception) {
                }
                runOnUiThread { result.error("write_failed", e.message, null) }
            }
        }.start()
    }

    private fun displayName(uri: Uri): String? = try {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
    } catch (_: Exception) {
        null
    }

    private companion object {
        const val APP_INFO_CHANNEL = "muthbat/app_info"
        const val SAVE_CHANNEL = "muthbat/file_save"
        const val SAVE_REQUEST = 0x4D53
    }
}
