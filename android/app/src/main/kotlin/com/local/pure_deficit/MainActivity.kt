package com.local.pure_deficit

import android.app.Activity
import android.content.Intent
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val tableCamera by lazy { TableCameraBridge(this) }
    private val stepCapture by lazy { StepCaptureBridge(this) }
    private val continuous by lazy { ContinuousBridge(this) }
    private val steps by lazy { StepReader(this) }

    private var notifications: StepNotificationBridge? = null

    override fun onResume() {
        super.onResume()
        notifications?.resume()
    }

    override fun onPause() {
        notifications?.pause()
        steps.stopSensor()
        super.onPause()
    }

    override fun onDestroy() {
        notifications?.dispose()
        notifications = null
        stepCapture.close()
        continuous.close()
        steps.close()
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        continuous.permissionResult(code, results)
        if (code == 704) steps.permissionResult(results.firstOrNull() == 0)
    }

    private var pending: MethodChannel.Result? = null
    private var exportText: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        notifications = StepNotificationBridge(this, messenger)
        MethodChannel(messenger, "pure_deficit/step_capture").setMethodCallHandler(stepCapture)
        MethodChannel(messenger, "pure_deficit/continuous").setMethodCallHandler(continuous)
        MethodChannel(messenger, "pure_deficit/steps").setMethodCallHandler(steps)
        MethodChannel(messenger, "pure_deficit/table_camera").setMethodCallHandler(tableCamera)
        val drafts = getSharedPreferences("ai_drafts", MODE_PRIVATE)
        MethodChannel(messenger, "pure_deficit/ai_drafts",
            io.flutter.plugin.common.StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue())
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "read" -> result.success(drafts.all)
                        "directory" -> result.success(java.io.File(noBackupFilesDir, "ai_draft_images").absolutePath)
                        "write" -> {
                            val key = requireNotNull(call.argument<String>("key"))
                            val value = call.argument<String>("value")
                            check(drafts.edit().putString(key, value).commit())
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("DRAFT", "无法访问本地草稿", null)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pure_deficit/documents")
            .setMethodCallHandler { call, result ->
                if (call.method !in listOf("export", "import")) {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (pending != null) {
                    result.error("BUSY", "文件选择器正在使用中", null)
                    return@setMethodCallHandler
                }
                val exporting = call.method == "export"
                val intent = Intent(if (exporting) Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT)
                    .addCategory(Intent.CATEGORY_OPENABLE)
                intent.type = if (exporting) "application/json" else "*/*"
                if (exporting) intent.putExtra(Intent.EXTRA_TITLE, "轻缺口-${SimpleDateFormat("yyyyMMdd-HHmmss", Locale.ROOT).format(Date())}.json")
                pending = result
                exportText = call.argument<String>("text")
                try {
                    startActivityForResult(intent, if (exporting) 701 else 702)
                } catch (e: Exception) {
                    pending = null
                    exportText = null
                    result.error("FILES", "无法打开系统文件选择器", null)
                }
            }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == StepCaptureBridge.REQUEST) return stepCapture.complete(resultCode, data)
        if (requestCode == TableCameraBridge.REQUEST) return tableCamera.complete(resultCode, data)
        if (requestCode == 703) steps.healthResult(resultCode, data)
        if (requestCode != 701 && requestCode != 702) return
        val reply = pending ?: return
        pending = null
        val text = exportText
        exportText = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            reply.success(null)
            return
        }
        Thread {
            try {
                val value: Any = if (requestCode == 701) {
                    val stream = contentResolver.openOutputStream(uri, "wt") ?: error("无法写入文件")
                    stream.bufferedWriter(Charsets.UTF_8).use { it.write(requireNotNull(text)) }
                    true
                } else {
                    val stream = contentResolver.openInputStream(uri) ?: error("无法读取文件")
                    stream.bufferedReader(Charsets.UTF_8).use { it.readText() }
                }
                runOnUiThread { reply.success(value) }
            } catch (e: Exception) {
                runOnUiThread { reply.error("FILES", "读写备份失败：${e.localizedMessage}", null) }
            }
        }.start()
    }
}
