package com.local.pure_deficit

import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Locale
import java.util.TimeZone
import kotlin.math.abs

internal typealias StepReply = Map<String, Any?>
internal fun response(status: String): StepReply = mapOf("status" to status)

internal data class StepClock(val wall: Long, val elapsed: Long, val zone: String, val boot: String)

// Main looper only. No token is sent through an Intent or saved across process death.
internal class StepGate {
    private var owner: String? = null
    var generation = 0L
        private set
    var running = false
        private set

    fun state(token: String?): String = when {
        owner == null -> "stopped"
        token != owner -> "mismatch"
        running -> "running"
        else -> "pending"
    }

    fun begin(token: String): Long {
        check(owner == null && token.isNotBlank())
        owner = token
        return ++generation
    }

    fun activate(id: Long): Boolean {
        if (id != generation || owner == null || running) return false
        running = true
        return true
    }

    fun clear(token: String?): Boolean {
        if (owner == null || (token != null && owner != token)) return false
        owner = null
        running = false
        return true
    }
}

internal class ContinuousLedger(private val origin: StepClock) {
    private val zone = TimeZone.getTimeZone(origin.zone)
    private val format = SimpleDateFormat("yyyy-MM-dd", Locale.US).apply { timeZone = zone }
    private var lastNs = -1L
    private var raw: Long? = null
    private var day = ""
    private var count: Long? = null
    private var time = 0L
    private var seen = origin

    private fun boundary(wall: Long): Calendar =
        Calendar.getInstance(zone, Locale.US).apply {
            timeInMillis = wall
            if (get(Calendar.HOUR_OF_DAY) < 4) add(Calendar.DAY_OF_MONTH, -1)
            set(Calendar.HOUR_OF_DAY, 4)
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }

    // Fail closed on clock discontinuity. Never re-interpret an old sample in a new zone.
    private fun validate(now: StepClock) {
        check(now.zone == origin.zone && now.boot == origin.boot && now.elapsed >= seen.elapsed && now.wall >= seen.wall)
        check(abs((now.wall - origin.wall) - (now.elapsed - origin.elapsed)) <= 2000)
        seen = now
    }

    fun sample(value: Long, nanos: Long, now: StepClock) {
        validate(now)
        if (nanos <= lastNs) return
        val ms = nanos / 1_000_000
        check(nanos >= 0 && ms <= now.elapsed && value >= 0)
        val old = raw
        // A cached initial on-change value may predate registration. It is a baseline only.

        check(old == null || value >= old)
        lastNs = nanos
        val at = origin.wall + (maxOf(ms, origin.elapsed) - origin.elapsed)
        val start = boundary(at)
        val key = format.format(start.time)
        if (old != null && value == old) return
        if (old != null && ms >= origin.elapsed) {
            val delta = value - old
            // TYPE_STEP_COUNTER timestamps the last step, not every step of a batch.
            // Across 04:00 retain a plausible first burst; otherwise only the known last step.
            count = if (day == key) (count ?: 0L) + delta
            else if (delta <= 1 + (at - start.timeInMillis) / 200) delta else 1L
        }
        raw = value
        day = key
        time = at
    }

    fun snapshot(now: StepClock): StepReply {
        validate(now)
        val today = format.format(boundary(now.wall).time)
        val result = mutableMapOf<String, Any?>("status" to "running", "day" to today, "count" to null)
        if (raw != null && day == today) {
            result.putAll(mapOf("count" to count, "time" to time, "raw" to raw,
                "elapsed" to (origin.elapsed + (time - origin.wall)), "zone" to origin.zone,
                "boot" to origin.boot))
        }
        return result
    }
}
