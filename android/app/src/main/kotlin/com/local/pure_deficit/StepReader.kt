package com.local.pure_deficit

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.*
import android.os.*
import android.provider.Settings
import androidx.annotation.RequiresApi
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.PermissionController
import androidx.health.connect.client.records.StepsRecord
import androidx.health.connect.client.request.AggregateRequest
import androidx.health.connect.client.time.TimeRangeFilter
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.time.Instant
import java.util.TimeZone
import java.util.UUID
import kotlinx.coroutines.*

class StepPrivacyActivity : Activity() {
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        AlertDialog.Builder(this).setTitle("轻缺口 · 步数使用说明")
            .setMessage("仅在主动开启后，前台读取本地 04:00 起的步数，用于估算活动热量。仅在设备内保存每日步数、修正量和必要的计步基线，不上传、不用于广告。关闭功能会清除当前日数据，既往记录保留在本机。可在系统设置撤销权限，清除应用数据可删除全部记录。")
            .setPositiveButton("知道了", null).setOnDismissListener { finish() }.show()
    }
}

private const val READ = "android.permission.health.READ_STEPS"
private const val MOTION = "android.permission.ACTIVITY_RECOGNITION"

@RequiresApi(28)
private object HealthSteps {
    fun available(a: Activity) =
        HealthConnectClient.getSdkStatus(a) == HealthConnectClient.SDK_AVAILABLE

    fun contract() = PermissionController.createRequestPermissionResultContract()

    suspend fun read(a: Activity, start: Long, end: Long, denied: () -> Unit, done: (Long?) -> Unit) {
        val client = HealthConnectClient.getOrCreate(a)
        if (READ !in client.permissionController.getGrantedPermissions()) return denied()
        val result = client.aggregate(AggregateRequest(
            metrics = setOf(StepsRecord.COUNT_TOTAL),
            timeRangeFilter = TimeRangeFilter.between(Instant.ofEpochMilli(start), Instant.ofEpochMilli(end))
        ))
        done(result[StepsRecord.COUNT_TOTAL])
    }
}

class StepReader(private val activity: Activity) : MethodChannel.MethodCallHandler, SensorEventListener {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val sensors = activity.getSystemService(SensorManager::class.java)
    private val handler = Handler(Looper.getMainLooper())
    private val session = UUID.randomUUID().toString()
    private var pending: MethodChannel.Result? = null
    private var listening = false
    private var authorizing = false
    private var zone = ""
    private val timeout = Runnable { finish("empty") }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (pending != null) return result.success(mapOf("status" to "busy"))
        pending = result
        zone = TimeZone.getDefault().id
        val ask = call.argument<Boolean>("ask") == true
        val start = call.argument<Long>("start")!!
        val end = call.argument<Long>("end")!!
        scope.launch {
            try {
                if (call.argument<Boolean>("sensor") == true) {
                    val counter = sensors.getDefaultSensor(Sensor.TYPE_STEP_COUNTER)
                        ?: return@launch finish("unavailable")
                    if (Build.VERSION.SDK_INT >= 29 &&
                        activity.checkSelfPermission(MOTION) != PackageManager.PERMISSION_GRANTED) {
                        permission(ask, MOTION)
                    } else {
                        listening = sensors.registerListener(this@StepReader, counter, SensorManager.SENSOR_DELAY_NORMAL)
                        if (listening) handler.postDelayed(timeout, 8000) else finish("unavailable")
                    }
                } else if (Build.VERSION.SDK_INT < 28 || !HealthSteps.available(activity)) {
                    finish("unavailable")
                } else if (start >= end) {
                    finish("empty")
                } else {
                    withTimeout(15000) {
                        HealthSteps.read(activity, start, end, { permission(ask, READ) }) {
                            finish(if (it == null) "empty" else "ok", it)
                        }
                    }
                }
            } catch (_: SecurityException) {
                finish("denied")
            } catch (_: Exception) {
                finish("failed")
            }
        }
    }

    private fun permission(ask: Boolean, name: String) {
        if (!ask) return finish("denied")
        authorizing = true
        if (name == READ && Build.VERSION.SDK_INT in 28..33) {
            activity.startActivityForResult(HealthSteps.contract().createIntent(activity, setOf(READ)), 703)
        } else {
            activity.requestPermissions(arrayOf(name), 704)
        }
    }

    fun healthResult(code: Int, data: Intent?) {
        if (Build.VERSION.SDK_INT >= 28) {
            permissionResult(runCatching { READ in HealthSteps.contract().parseResult(code, data) }.getOrDefault(false))
        }
    }

    fun permissionResult(granted: Boolean) {
        if (authorizing) finish(if (granted) "granted" else "cancelled")
    }

    override fun onSensorChanged(event: SensorEvent) {
        if (!listening) return
        val boot = if (Build.VERSION.SDK_INT >= 24) runCatching {
            Settings.Global.getInt(activity.contentResolver, Settings.Global.BOOT_COUNT, -1)
        }.getOrDefault(-1) else -1
        finish("ok", event.values[0].toLong(), if (boot < 0) session else boot.toString())
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    private fun finish(status: String, count: Long? = null, boot: String? = null) {
        handler.removeCallbacks(timeout)
        if (listening) sensors.unregisterListener(this)
        listening = false
        authorizing = false
        val reply = pending ?: return
        pending = null
        reply.success(mapOf("status" to if (zone == TimeZone.getDefault().id) status else "failed",
            "count" to count, "boot" to boot, "zone" to zone, "elapsed" to SystemClock.elapsedRealtime()))
    }

    fun stopSensor() {
        if (listening) finish("empty")
    }

    fun close() {
        scope.cancel()
        finish("failed")
    }
}
