package com.local.pure_deficit

import android.app.Activity
import android.app.DownloadManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import java.io.FileNotFoundException
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

internal class AppUpdates(private val activity: Activity) {
    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "pure_deficit/updates").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "version" -> {
                        @Suppress("DEPRECATION")
                        val info = activity.packageManager.getPackageInfo(activity.packageName, 0)
                        @Suppress("DEPRECATION")
                        val code = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()
                        result.success(mapOf("name" to info.versionName, "build" to code.toString()))
                    }
                    "open" -> {
                        open(Uri.parse(call.arguments as String))
                        result.success(null)
                    }
                    "download" -> {
                        val uri = Uri.parse(requireNotNull(call.argument<String>("url")))
                        val filename = requireNotNull(call.argument<String>("filename"))
                        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                            // Browsers can save to public Downloads on older Android without
                            // asking the ledger for storage access.
                            open(uri)
                            result.success("已在浏览器打开 APK 下载")
                        } else {
                            Thread {
                                try {
                                    val message = enqueue(uri, filename)
                                    activity.runOnUiThread { result.success(message) }
                                } catch (e: Exception) {
                                    activity.runOnUiThread { result.error("DOWNLOAD", "无法启动系统下载，请重试", null) }
                                }
                            }.start()
                        }
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("SYSTEM", "无法完成系统操作，请检查是否有可用的浏览器或下载服务", null)
            }
        }
    }

    private fun open(uri: Uri) = activity.startActivity(Intent(Intent.ACTION_VIEW, uri))

    private fun enqueue(uri: Uri, filename: String): String {
        val manager = activity.getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
        // Across page visits and process restarts, keep using an active download.
        val existing = DownloadManager.Query().setFilterByStatus(
            DownloadManager.STATUS_PENDING or DownloadManager.STATUS_RUNNING or
                DownloadManager.STATUS_PAUSED or DownloadManager.STATUS_SUCCESSFUL
        )
        manager.query(existing).use { rows ->
            val source = rows.getColumnIndexOrThrow(DownloadManager.COLUMN_URI)
            val status = rows.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS)
            while (rows.moveToNext()) {
                if (rows.getString(source) != uri.toString()) continue
                if (rows.getInt(status) != DownloadManager.STATUS_SUCCESSFUL) {
                    return "APK 正在系统下载队列中"
                }
                val id = rows.getLong(rows.getColumnIndexOrThrow(DownloadManager.COLUMN_ID))
                try {
                    manager.openDownloadedFile(id).close()
                    return "APK 已下载，可在系统“下载”中打开"
                } catch (_: FileNotFoundException) {
                    // The user can remove the APK separately in a file manager.
                }
            }
        }
        val request = DownloadManager.Request(uri)
            .setTitle(filename)
            .setMimeType("application/vnd.android.package-archive")
            .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
            .setDestinationInExternalPublicDir(Environment.DIRECTORY_DOWNLOADS, filename)
        manager.enqueue(request)
        return "已加入系统下载队列，可在系统“下载”中查看进度"
    }
}
