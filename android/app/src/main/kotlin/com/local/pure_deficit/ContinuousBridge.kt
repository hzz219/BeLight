package com.local.pure_deficit

import android.Manifest
import android.app.Activity
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal const val STEP_CHANNEL = "continuous_steps_v1"
private const val REQUEST = 714

internal fun Context.counter(): Sensor? =
    getSystemService(SensorManager::class.java).getDefaultSensor(Sensor.TYPE_STEP_COUNTER)

private fun Context.missing() = listOfNotNull(
    Manifest.permission.ACTIVITY_RECOGNITION.takeIf { Build.VERSION.SDK_INT >= 29 },
    Manifest.permission.POST_NOTIFICATIONS.takeIf { Build.VERSION.SDK_INT >= 33 }
).filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }

internal fun Context.allowed(): Boolean {
    if (missing().isNotEmpty()) return false
    val nm = getSystemService(NotificationManager::class.java)
    if (Build.VERSION.SDK_INT >= 24 && !nm.areNotificationsEnabled()) return false
    return Build.VERSION.SDK_INT < 26 ||
        nm.getNotificationChannel(STEP_CHANNEL)?.importance != NotificationManager.IMPORTANCE_NONE
}

private fun Activity.foreground() = !isFinishing && !isDestroyed && hasWindowFocus() &&
    (this as LifecycleOwner).lifecycle.currentState == Lifecycle.State.RESUMED

class ContinuousBridge(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private val handler = Handler(Looper.getMainLooper())
    private var requestOpen = false
    private var preparing: String? = null
    private var waiting: MethodChannel.Result? = null
    private var closed = false

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val args = call.arguments
        val input = (args as? Map<*, *>)?.get("token")
        val token = (input as? String)?.takeIf { it.isNotBlank() }
        when (call.method) {
            "stop" -> {
                if ((args == null || args is Map<*, *>) && (input == null || token != null)) {
                    if (token == null || preparing == token) finish("denied")
                    StepHost.stop(token)
                }
                result.success(null)
            }
            "prepare" -> {
                if (token == null || closed || waiting != null || requestOpen || !activity.foreground()) {
                    result.success(response("denied"))
                    return
                }
                preparing = token
                waiting = result
                try {
                    if (activity.counter() == null) return finish("unavailable")
                    val missing = activity.missing()
                    if (missing.isEmpty()) return ready(0)
                    requestOpen = true
                    activity.requestPermissions(missing.toTypedArray(), REQUEST)
                } catch (_: Exception) {
                    requestOpen = false
                    finish("denied")
                }
            }
            "status" -> result.success(StepHost.status(token))
            "start" -> {
                if (closed || token == null || waiting != null || !activity.foreground())
                    result.success(response("failed"))
                else StepHost.start(activity, token, result)
            }
            else -> result.notImplemented()
        }
    }

    fun permissionResult(code: Int, results: IntArray) {
        if (code != REQUEST || !requestOpen) return
        requestOpen = false
        if (results.isEmpty() || results.any { it != PackageManager.PERMISSION_GRANTED }) finish("denied")
        else ready(60)
    }

    private fun ready(retries: Int) {
        if (waiting == null) return
        if (!activity.foreground() && retries > 0) {
            handler.postDelayed({ ready(retries - 1) }, 50)
            return
        }
        finish(if (activity.foreground() && runCatching { activity.allowed() }.getOrDefault(false))
            "granted" else "denied")
    }

    private fun finish(status: String) {
        handler.removeCallbacksAndMessages(null)
        preparing = null
        val reply = waiting
        waiting = null
        reply?.success(response(status))
    }

    fun close() {
        closed = true
        finish("denied")
        if (StepHost.launching === activity) StepHost.stop(null)
    }
}

// All callers including sensor callbacks and the notification receiver run on the main looper.
internal object StepHost {
    private val gate = StepGate()
    private val handler = Handler(Looper.getMainLooper())
    private var service: ContinuousStepService? = null
    private val replies = mutableListOf<MethodChannel.Result>()
    var launching: Activity? = null
        private set

    fun start(activity: Activity, token: String, result: MethodChannel.Result) {
        when (gate.state(token)) {
            "pending" -> { replies.add(result); return }
            "running", "mismatch" -> { result.success(status(token)); return }
        }
        try {
            if (activity.counter() == null) return result.success(response("unavailable"))
            if (!activity.allowed()) return result.success(response("denied"))
            val id = gate.begin(token)
            replies.add(result)
            launching = activity
            val intent = Intent(activity, ContinuousStepService::class.java).putExtra("generation", id)
            handler.postDelayed({ if (pending(id)) stop(null, "failed") }, 8000)
            // Only from a resumed foreground Activity. A canceled launch can then exit
            // before promotion without violating the startForegroundService deadline.
            val component = activity.startService(intent)
            if (component == null) stop(null, "failed")
        } catch (e: Exception) {
            val error = if (e is SecurityException) "denied" else "failed"
            if (launching === activity) stop(null, error) else result.success(response(error))
        }
    }

    fun pending(id: Long) = launching != null && gate.generation == id
    fun active(instance: ContinuousStepService) = service === instance && gate.running

    fun attach(instance: ContinuousStepService, id: Long) {
        if (!pending(id)) {
            if (launching == null && service == null) instance.release()
            return
        }
        service = instance
        if (launching?.foreground() != true) return stop(null, "failed")
        try {
            val failure = instance.listen()
            if (failure != null) return stop(null, failure)
            check(gate.activate(id))
            resolve(instance.read())
        } catch (e: Exception) {
            stop(null, if (e is SecurityException) "denied" else "failed")
        }
    }

    fun status(token: String?): StepReply = when (val state = gate.state(token)) {
        "pending" -> response("stopped")
        "running" -> try {
            checkNotNull(service).read()
        } catch (e: Exception) {
            val failure = if (e is SecurityException) "denied" else "failed"
            stop(null, failure)
            response(failure)
        }
        else -> response(state)
    }

    fun stop(token: String?, reason: String = "stopped") {
        if (!gate.clear(token)) return
        val old = service
        service = null
        old?.release()
        resolve(response(reason))
    }

    private fun resolve(value: StepReply) {
        launching = null
        handler.removeCallbacksAndMessages(null)
        val callbacks = replies.toList()
        replies.clear()
        callbacks.forEach { it.success(value) }
    }
}