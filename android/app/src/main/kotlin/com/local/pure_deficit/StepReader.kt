package com.local.pure_deficit

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.*
import android.os.*
import android.net.Uri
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
            .setMessage("主动开启后，前台读取本地 04:00 起的步数，用于估算活动热量。单独开启连续计步后，健康前台服务会持续监听手机计步器，可从通知停止。仅在设备内保存每日步数、修正量和必要的计步基线，不上传、不用于广告。关闭功能会清除当前日数据，既往记录保留在本机。可在系统设置撤销权限，清除应用数据可删除全部记录。")
            .setPositiveButton("知道了", null).setOnDismissListener { finish() }.show()
    }
}

private const val READ = "android.permission.health.READ_STEPS"
private const val MOTION = "android.permission.ACTIVITY_RECOGNITION"

@RequiresApi(28)
private object HealthSteps {
    fun issue(a: Activity): String? = when (HealthConnectClient.getSdkStatus(a)) {
        HealthConnectClient.SDK_AVAILABLE -> null
        HealthConnectClient.SDK_UNAVAILABLE_PROVIDER_UPDATE_REQUIRED ->
            if (Build.VERSION.SDK_INT >= 34) "update" else "install"
        else -> "unavailable"
    }

    fun settings() = Intent(HealthConnectClient.ACTION_HEALTH_CONNECT_SETTINGS)

    fun contract() = PermissionController.createRequestPermissionResultContract()

    suspend fun granted(a: Activity) = READ in HealthConnectClient.getOrCreate(a).permissionController.getGrantedPermissions()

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
    private var vivoRead: Job? = null
    private var listening = false
    private var authorizing = false
    private var zone = ""
    private var samples: CounterWindow? = null
    private val timeout = Runnable {
        samples?.timeout()?.let { reportCounter(it) } ?: finish("empty")
    }

    private fun open(action: String?): Boolean = runCatching {
        val intent = when (action) {
            "install" -> Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=com.google.android.apps.healthdata"))
                .setPackage("com.android.vending")
            "update" -> Intent(Settings.ACTION_SETTINGS)
            "sensor", "system", "vivo" -> Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${activity.packageName}"))
            "health" -> if (Build.VERSION.SDK_INT >= 28) HealthSteps.settings() else return false
            else -> return false
        }
        activity.startActivity(intent)
        true
    }.getOrDefault(false)

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "open") return result.success(open(call.argument<String>("action")))
        if (call.method == "cancelRecords") {
            vivoRead?.cancel()
            return result.success(null)
        }
        if (call.method == "sources") {
            val health = runCatching {
                if (Build.VERSION.SDK_INT < 28) "unavailable"
                else HealthSteps.issue(activity) ?: "available"
            }.getOrDefault("unavailable")
            scope.launch {
                val available = withContext(Dispatchers.IO) { VivoSteps.available(activity) }
                result.success(mapOf(
                "vivoDevice" to (Build.MANUFACTURER.equals("vivo", true) || Build.BRAND.equals("iQOO", true)),
                "vivo" to available,
                "system" to MiSteps.available(activity), "health" to health))
            }
            return
        }
        if (call.method == "access") {
            scope.launch {
                val granted = runCatching {
                    if (call.argument<Boolean>("sensor") == true) {
                        Build.VERSION.SDK_INT < 29 ||
                            activity.checkSelfPermission(MOTION) == PackageManager.PERMISSION_GRANTED
                    } else if (Build.VERSION.SDK_INT >= 28 && HealthSteps.issue(activity) == null) {
                        withTimeout(3000) { HealthSteps.granted(activity) }
                    } else null
                }.getOrNull()
                result.success(granted)
            }
            return
        }
        if (call.method != "read") return result.notImplemented()
        if (listening && (call.argument<Boolean>("recordsOnly") == true ||
                call.argument<Boolean>("sensor") != true)) stopSensor()
        if (pending != null) return result.success(mapOf("status" to "busy"))
        pending = result
        zone = TimeZone.getDefault().id
        val ask = call.argument<Boolean>("ask") == true
        val start = call.argument<Long>("start")!!
        val end = call.argument<Long>("end")!!
        scope.launch {
            try {
                if (call.argument<Boolean>("sensor") == true) {
                    if (call.argument<Boolean>("vivo") == true) {
                        vivoRead = coroutineContext.job
                        if (!withContext(Dispatchers.IO) { VivoSteps.available(activity) }) {
                            return@launch finish("unavailable")
                        }
                        if (Build.VERSION.SDK_INT >= 29 &&
                            activity.checkSelfPermission(MOTION) != PackageManager.PERMISSION_GRANTED) {
                            vivoRead = null
                            return@launch permission(ask, MOTION)
                        }
                        val total = VivoSteps.read(activity, start, end)
                        if (Build.VERSION.SDK_INT >= 29 &&
                            activity.checkSelfPermission(MOTION) != PackageManager.PERMISSION_GRANTED) {
                            return@launch finish("denied")
                        }
                        if (total == null || total !in 0L..200000L) return@launch finish("empty")
                        return@launch finish("ok", total, vivo = true)
                    }
                    val system = call.argument<Boolean>("counterOnly") != true && MiSteps.available(activity)
                    val recordsOnly = call.argument<Boolean>("recordsOnly") == true
                    if (recordsOnly && !system) return@launch finish("unavailable")
                    val counter = if (recordsOnly) null else sensors.getDefaultSensor(Sensor.TYPE_STEP_COUNTER)
                    if (counter == null && !system) return@launch finish("unavailable")
                    if (Build.VERSION.SDK_INT >= 29 &&
                        activity.checkSelfPermission(MOTION) != PackageManager.PERMISSION_GRANTED) {
                        permission(ask, MOTION)
                    } else {
                        if (system && start < end) {
                            val steps = MiSteps.read(activity, start, end)
                            if (steps != null && steps > 0) return@launch finish("ok", steps, mi = true)
                        }
                        if (counter == null) return@launch finish("empty")
                        samples = CounterWindow(call.argument<Number>("previous")?.toLong())
                        listening = sensors.registerListener(this@StepReader, counter, SensorManager.SENSOR_DELAY_NORMAL)
                        if (listening) handler.postDelayed(timeout, 12000) else finish("unavailable")
                    }
                } else if (Build.VERSION.SDK_INT < 28) {
                    finish("unavailable")
                } else {
                    HealthSteps.issue(activity)?.let { return@launch finish(it) }
                    if (start >= end) return@launch finish("empty")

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
        val value = event.values.firstOrNull() ?: return
        if (!value.isFinite() || value < 0) return
        samples?.accept(value.toLong())?.let { reportCounter(it) }
    }

    private fun reportCounter(value: Long) {
        val boot = if (Build.VERSION.SDK_INT >= 24) runCatching {
            Settings.Global.getInt(activity.contentResolver, Settings.Global.BOOT_COUNT, -1)
        }.getOrDefault(-1) else -1
        finish("ok", value, if (boot < 0) session else boot.toString())
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    private fun finish(status: String, count: Long? = null, boot: String? = null, mi: Boolean = false, vivo: Boolean = false) {
        vivoRead = null
        handler.removeCallbacks(timeout)
        if (listening) sensors.unregisterListener(this)
        samples = null
        listening = false
        authorizing = false
        val reply = pending ?: return
        pending = null
        reply.success(mapOf("status" to if (zone == TimeZone.getDefault().id) status else "failed",
            "mi" to mi, "vivo" to vivo, "verifiedZero" to (vivo && count == 0L), "count" to count, "boot" to boot, "zone" to zone, "elapsed" to SystemClock.elapsedRealtime()))
    }

    fun stopSensor() {
        vivoRead?.cancel()
        if (listening) finish("empty")
    }

    fun close() {
        scope.cancel()
        finish("failed")
    }
}
