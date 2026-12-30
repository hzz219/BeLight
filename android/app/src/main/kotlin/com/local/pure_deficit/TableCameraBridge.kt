package com.local.pure_deficit

import android.app.Activity
import android.content.Context
import android.content.Intent
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** Only private files generated for a persisted, random capture id cross this boundary. */
internal class TableCameraBridge(private val host: Activity) : MethodChannel.MethodCallHandler {
    companion object {
        const val INTERRUPTED = Activity.RESULT_FIRST_USER + 1
        const val REQUEST = 705
        const val TOKEN = "captureToken"
        private val valid = Regex("[0-9a-f]{32}")

        fun file(context: Context, token: String, writing: Boolean = false): File {
            require(valid.matches(token))
            val parent = File(context.cacheDir, "table_camera")
            check(parent.canonicalFile == File(context.cacheDir.canonicalFile, "table_camera"))
            check(parent.isDirectory || parent.mkdirs())
            val output = File(parent, token + if (writing) ".part" else ".jpg")
            check(output.canonicalFile == File(parent.canonicalFile, output.name))
            return output
        }
    }

    private var waiting: Pair<String, MethodChannel.Result>? = null

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val token = call.argument<String>(TOKEN).orEmpty()
        try {
            if (call.method == "sweep") {
                // Only our private staging directory; no album or picker paths.
                if (waiting == null) {
                    val dir = File(host.cacheDir, "table_camera")
                    if (dir.canonicalFile == File(host.cacheDir.canonicalFile, dir.name)) {
                        // An interrupted CameraX write may leave its own temporary file.
                        dir.listFiles()?.forEach { item ->
                            if (item.isFile && item.canonicalFile.parentFile == dir.canonicalFile) {
                                item.delete()
                            }
                        }
                    }
                }
                result.success(null)
                return
            }
            val target = file(host, token)
            when (call.method) {
                "discard" -> {
                    if (waiting?.first != token) {
                        target.delete()
                        file(host, token, true).delete()
                    }
                    result.success(null)
                }
                "recover" -> result.success(target.takeIf { it.isFile }?.absolutePath)
                "capture" -> {
                    if (waiting != null) return result.error("BUSY", "相机正在使用中", null)
                    check(!target.exists() && !file(host, token, true).exists())
                    val intent = Intent(host, TableCameraActivity::class.java).putExtra(TOKEN, token)
                    waiting = token to result
                    host.startActivityForResult(intent, REQUEST)
                }
                else -> result.notImplemented()
            }
        } catch (_: Exception) {
            if (waiting?.second === result) waiting = null
            result.error("CAMERA", "无法打开相机或访问本机缓存", null)
        }
    }

    fun complete(code: Int, data: Intent?) {
        val (token, result) = waiting ?: return
        waiting = null
        if (data != null && data.getStringExtra(TOKEN) != token) {
            result.error("STALE", "拍照请求已失效", null)
            return
        }
        try {
            val photo = file(host, token)
            when {
                code == Activity.RESULT_OK && data != null && photo.isFile ->
                    result.success(photo.absolutePath)
                code == INTERRUPTED -> result.error("INTERRUPTED", "拍摄中断", null)
                code == Activity.RESULT_CANCELED -> result.success(null)
                else -> result.error("CAMERA", "无法拍照，可改用相册", null)
            }
        } catch (_: Exception) {
            result.error("PHOTO", "无法读取照片", null)
        }
    }
}
