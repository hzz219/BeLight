package com.local.pure_deficit

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.database.Cursor
import android.net.Uri
import android.os.Build
import android.os.CancellationSignal
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.resume
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull

// https://dev.mi.com/xiaomihyperos/documentation/detail?pId=1603
object MiSteps {
    private const val AUTHORITY = "com.miui.providers.steps"
    private const val READ = "miui.permission.READ_STEPS"
    private const val MAX_STEPS = 200_000L
    private const val MAX_ROWS = 4096
    private val busy = AtomicBoolean()

    // Candidate only. Some ROMs export a provider but never supply supported modes.
    fun available(activity: Activity): Boolean = trusted(activity)

    @Suppress("DEPRECATION")
    private fun trusted(context: Context): Boolean = try {
        val pm = context.packageManager
        val provider = pm.resolveContentProvider(AUTHORITY, 0)
        val app = provider?.applicationInfo
        val system = ApplicationInfo.FLAG_SYSTEM or ApplicationInfo.FLAG_UPDATED_SYSTEM_APP
        Build.MANUFACTURER.equals("Xiaomi", true) &&
            listOf("Xiaomi", "Redmi", "POCO").any { Build.BRAND.equals(it, true) } &&
            pm.hasSystemFeature(PackageManager.FEATURE_TELEPHONY) &&
            provider != null && provider.exported && provider.enabled &&
            AUTHORITY in provider.authority.split(';') &&
            app != null && app.enabled && (app.flags and system) != 0
    } catch (_: Exception) {
        false
    }

    private fun permitted(context: Context): Boolean =
        context.checkSelfPermission(READ) == PackageManager.PERMISSION_GRANTED &&
            (Build.VERSION.SDK_INT < 29 ||
                context.checkSelfPermission(Manifest.permission.ACTIVITY_RECOGNITION) ==
                    PackageManager.PERMISSION_GRANTED)

    suspend fun read(activity: Activity, start: Long, end: Long): Long? {
        // Epoch milliseconds, one logical day including a possible DST transition.
        if (start < 1_000_000_000_000L || end <= start ||
            end - start > 26 * 3_600_000L || end > System.currentTimeMillis()) return null
        val context = activity.applicationContext
        return withTimeoutOrNull(5000) {
            suspendCancellableCoroutine { result ->
                val signal = CancellationSignal()
                result.invokeOnCancellation {
                    // Remote cancellation can itself block in Binder.
                    Dispatchers.IO.dispatch(result.context, Runnable {
                        try { signal.cancel() } catch (_: Exception) { /* provider died */ }
                    })
                }
                // A provider may ignore cancellation. Bound outstanding calls to one,
                // and never retain the Activity in the blocking work.
                Dispatchers.IO.dispatch(result.context, Runnable {
                    if (!busy.compareAndSet(false, true)) {
                        result.resume(null)
                        return@Runnable
                    }
                    val total = try {
                        if (result.isActive && trusted(context) && permitted(context)) {
                            query(context, start, end, signal)?.takeIf {
                                end <= System.currentTimeMillis() && permitted(context)
                            }
                        } else null
                    } catch (_: Exception) {
                        null
                    } finally {
                        busy.set(false)
                    }
                    result.resume(total)
                })
            }
        }
    }

    private data class Batch(val begin: Long, val finish: Long, val mode: Long, val steps: Long)

    private fun query(context: Context, start: Long, end: Long, signal: CancellationSignal): Long? {
        val columns = arrayOf("_id", "_begin_time", "_end_time", "_mode", "_steps")
        signal.throwIfCanceled()
        return context.contentResolver.query(
            Uri.parse("content://$AUTHORITY/item"), columns,
            "_begin_time >= ? AND _end_time > ? AND _end_time <= ? AND _mode IN (2,3)",
            arrayOf(start.toString(), start.toString(), end.toString()), "_id ASC", signal
        )?.use { cursor ->
            val (id, begin, finish, mode, steps) = columns.map(cursor::getColumnIndexOrThrow)
            val seen = HashMap<Long, Batch>()
            var total = 0L
            var rows = 0
            while (cursor.moveToNext()) {
                signal.throwIfCanceled()
                if (++rows > MAX_ROWS) return null
                val kind = cursor.integer(mode)
                if (kind != 2L && kind != 3L) continue
                val from = cursor.integer(begin)
                val to = cursor.integer(finish)
                // No per-step timestamps. Exclude straddling batches instead of
                // charging the new day for steps before 04:00.
                if (from < start || to <= start || to > end) continue
                val key = cursor.integer(id)
                val count = cursor.integer(steps)
                if (from > to || key <= 0 || count !in 0..MAX_STEPS) return null
                val batch = Batch(from, to, kind, count)
                val previous = seen.put(key, batch)
                if (previous != null && previous != batch) return null
                if (previous == null) total += count
                if (total > MAX_STEPS) return null
            }
            total.takeIf { seen.isNotEmpty() && rows == cursor.count }
        }
    }

    private fun Cursor.integer(index: Int): Long {
        require(getType(index) == Cursor.FIELD_TYPE_INTEGER)
        return getLong(index)
    }
}
