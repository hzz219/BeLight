package com.local.pure_deficit

import android.app.Notification
import android.os.Build
import android.os.Process
import android.service.notification.NotificationListenerService
import com.local.pure_deficit.ForegroundSteps.Companion.state

class StepNotificationService : NotificationListenerService() {
    override fun onListenerConnected() {
        val request = ForegroundSteps.pending
        val result = try {
            if (request == null) return
            val status = request.check()
            if (status == "ok") snapshot(request) else state(status)
        } catch (_: Exception) {
            state("failed")
        } finally {
            if (Build.VERSION.SDK_INT >= 24) runCatching { requestUnbind() }
        }
        if (request != null) {
            val status = request.check()
            request.finish(if (status == "ok") result else state(status))
        }
    }

    private fun snapshot(request: ForegroundSteps.Ticket): Map<String, Any> {
        var count: Int? = null
        var time = 0L
        var stale = false
        for (item in activeNotifications ?: return state("failed")) {
            if (!StepNotificationRules.eligible(request.pkg, item.packageName,
                    item.user == Process.myUserHandle())) continue
            if (Build.VERSION.SDK_INT >= 29 && item.opPkg != request.pkg) continue
            val n = item.notification
            if (n.category !in allowedCategories ||
                n.flags and Notification.FLAG_GROUP_SUMMARY != 0 ||
                n.visibility == Notification.VISIBILITY_SECRET) continue
            if (!StepNotificationRules.fresh(request.start, request.end, item.postTime, n.`when`, item.isOngoing)) {
                stale = true
                continue
            }
            val status = request.check()
            if (status != "ok") return state(status)
            val extras = n.extras ?: continue
            val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty()
            val body = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString().orEmpty()
            val big = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString().orEmpty()
            val variants = listOf(body, big).filter { it.isNotBlank() }.distinct().ifEmpty { listOf("") }
            // An old app-supplied creation time cannot substitute for explicit daily wording.
            val allowImplicitDay = item.isOngoing && n.`when` >= request.start
            val readings = variants.map { StepNotificationRules.parse("$title\n$it", allowImplicitDay) }
            if (readings.all { it == null }) continue
            val value = readings.distinct().singleOrNull() ?: return state("empty")
            if (count != null && count != value) return state("empty")
            count = value
            time = maxOf(time, item.postTime)
        }
        return mapOf("status" to "ok", "count" to (count ?: return state(if (stale) "stale" else "empty")),
            "time" to time, "package" to request.pkg)
    }

    private companion object {
        val allowedCategories = setOf(null, Notification.CATEGORY_STATUS,
            Notification.CATEGORY_PROGRESS, Notification.CATEGORY_SERVICE)
    }
}