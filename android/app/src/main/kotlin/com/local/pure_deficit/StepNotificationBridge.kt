package com.local.pure_deficit

import android.app.Activity
import android.app.KeyguardManager
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import android.service.notification.NotificationListenerService
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.TimeZone

internal class StepNotificationBridge(activity: Activity, messenger: BinaryMessenger) {
    private val reader = ForegroundSteps(activity)
    private val channel = MethodChannel(messenger, "pure_deficit/step_notifications")
    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "apps" -> result.success(reader.apps())
                "openSettings" -> result.success(reader.settings())
                "cancel" -> { reader.cancel(); result.success(null) }
                "status", "read" -> {
                    val args = call.arguments as? Map<*, *>
                    reader.request(call.method == "read", args?.get("package") as? String ?: "",
                        args?.get("start") as? Long ?: 0L, args?.get("end") as? Long ?: 0L,
                        result::success)
                }
                else -> result.notImplemented()
            }
        }
    }
    fun resume() = reader.resume()
    fun pause() = reader.pause()
    fun dispose() {
        pause()
        channel.setMethodCallHandler(null)
    }
}

internal class ForegroundSteps(private val activity: Activity) {
    private val component = ComponentName(activity, StepNotificationService::class.java)
    private var resumed = false
    private val handler = Handler(Looper.getMainLooper())
    fun resume() { resumed = true }
    fun pause() { resumed = false; cancel() }
    fun cancel() { pending?.takeIf { it.owner === this }?.finish(state("failed")) }

    private fun installed(pkg: String) = pkg in StepNotificationRules.apps && runCatching {
        activity.packageManager.getApplicationInfo(pkg, 0).enabled
    }.getOrDefault(false)

    fun apps() = StepNotificationRules.apps.filterKeys(::installed)

    private fun visible() = resumed && !activity.isFinishing && !activity.isDestroyed &&
        activity.hasWindowFocus() && activity.getSystemService(PowerManager::class.java).isInteractive &&
        !activity.getSystemService(KeyguardManager::class.java).isKeyguardLocked

    fun settings(): Boolean {
        if (Build.VERSION.SDK_INT < 27 || !visible()) return false
        cancel()
        if (Build.VERSION.SDK_INT >= 30 && runCatching {
                activity.startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS)
                    .putExtra(Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME, component.flattenToString()))
            }.isSuccess) return true
        return runCatching {
            activity.startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
        }.isSuccess
    }

    fun request(read: Boolean, pkg: String, start: Long, end: Long, reply: (Map<String, Any>) -> Unit) {
        val ticket = Ticket(pkg, start, end, reply)
        val status = ticket.check()
        when {
            status != "ok" || !read -> reply(state(status))
            pending != null -> reply(state("busy"))
            else -> {
                pending = ticket
                handler.postDelayed(ticket.timeout, 4000)
                try {
                    NotificationListenerService.requestRebind(component)
                } catch (_: Exception) { ticket.finish(state("failed")) }
            }
        }
    }

    internal inner class Ticket(val pkg: String, val start: Long, val end: Long,
                                private val reply: (Map<String, Any>) -> Unit) {
        val owner = this@ForegroundSteps
        val timeout = Runnable { finish(state("failed")) }
        private val wall = System.currentTimeMillis()
        private val elapsed = SystemClock.elapsedRealtime()
        private val zone = TimeZone.getDefault().id
        fun check(): String = try {
            val now = System.currentTimeMillis()
            val age = SystemClock.elapsedRealtime() - elapsed
            when {
                Build.VERSION.SDK_INT < 27 -> "unavailable"
                !installed(pkg) -> "missing"
                !activity.getSystemService(NotificationManager::class.java)
                    .isNotificationListenerAccessGranted(component) -> "denied"
                !visible() || age !in 0L..3999L -> "failed"
                now < wall || kotlin.math.abs(now - wall - age) > 1000 ||
                    zone != TimeZone.getDefault().id ||
                    !StepNotificationRules.validWindow(start, end, now) -> "stale"
                else -> "ok"
            }
        } catch (_: Exception) { "failed" }

        fun finish(value: Map<String, Any>) {
            if (pending !== this) return
            pending = null
            handler.removeCallbacks(timeout)
            reply(value)
        }
    }

    companion object {
        // Activity, channel and listener callbacks all run on the application main looper.
        var pending: ForegroundSteps.Ticket? = null
            private set
        fun state(status: String): Map<String, Any> = mapOf("status" to status)
    }
}