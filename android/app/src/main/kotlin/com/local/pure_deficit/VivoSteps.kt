package com.local.pure_deficit

import android.Manifest
import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.content.pm.PermissionInfo
import android.net.Uri
import android.os.Build
import android.os.Bundle
import java.time.Instant
import java.time.ZoneId
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.resume
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull

object VivoSteps {
    private const val AUTH = "com.vivo.assistant.step.provider"
    private const val OWNER = "com.vivo.assistant"
    private const val ACCESS = "com.vivo.assistant.StepProvider"
    private val reader = VivoSnapshot()

    // Discovery only. The UI may need to request motion permission after selection.
    fun available(context: Context): Boolean = try {
        Build.VERSION.SDK_INT >= 29 && identity(context) != null
    } catch (_: Exception) {
        false
    }

    @Suppress("DEPRECATION", "NewApi")
    private fun identity(context: Context): String? {
        if (Build.VERSION.SDK_INT < 29 || !VivoSnapshot.phone(Build.MANUFACTURER, Build.BRAND, Build.MODEL))
            return null
        val pm = context.packageManager
        if (!pm.hasSystemFeature(PackageManager.FEATURE_TELEPHONY)) return null
        val provider = pm.resolveContentProvider(AUTH, 0) ?: return null
        val app = provider.applicationInfo ?: return null
        if (provider.packageName != OWNER || app.packageName != OWNER ||
            AUTH !in provider.authority.split(';') || !provider.exported || !provider.enabled ||
            !app.enabled || app.flags and (ApplicationInfo.FLAG_SYSTEM or
                ApplicationInfo.FLAG_UPDATED_SYSTEM_APP) == 0 ||
            (provider.readPermission != null && provider.readPermission != ACCESS)) return null

        val permission = pm.getPermissionInfo(ACCESS, 0)
        if (permission.packageName != OWNER || permission.protection != PermissionInfo.PROTECTION_NORMAL ||
            permission.protectionFlags != 0 ||
            context.checkSelfPermission(ACCESS) != PackageManager.PERMISSION_GRANTED) return null

        // Android authenticates the installed system image and its signed updates.
        val pkg = pm.getPackageInfo(OWNER, PackageManager.GET_SIGNING_CERTIFICATES)
        if (pkg.applicationInfo?.uid != app.uid || pkg.packageName != OWNER) return null
        val signer = pkg.signingInfo?.apkContentsSigners?.singleOrNull() ?: return null
        if (signer.toByteArray().isEmpty()) return null
        return "${provider.name}:${app.uid}:${pkg.lastUpdateTime}:${signer.toCharsString()}"
    }

    // Call only after explicit source selection. The snapshot is cumulative since midnight.
    suspend fun read(context: Context, start: Long, end: Long): Long? {
        if (Build.VERSION.SDK_INT < 29) return null
        val app = context.applicationContext ?: return null
        return reader.read(start, end, authorized = {
            if (app.checkSelfPermission(Manifest.permission.ACTIVITY_RECOGNITION) ==
                PackageManager.PERMISSION_GRANTED) identity(app) else null
        }) { summary ->
            val uri = Uri.parse("content://$AUTH")
            val reply = if (summary) {
                val args = Bundle().apply { putBoolean("ignore", true) }
                app.contentResolver.call(uri, "updateTodaySportAIDLBean", null, args)
            } else {
                app.contentResolver.call(uri, "canJoviStep", null, null)
            }
            @Suppress("DEPRECATION")
            if (reply == null) null else VivoSnapshot.decode(summary, reply.keySet()) { reply.get(it) }
        }
    }
}

@Suppress("NewApi") // Entered only on API 29+.
internal class VivoSnapshot(private val timeoutMs: Long = 3500L) {
    private val busy = AtomicBoolean()

    companion object {
        fun phone(maker: String?, brand: String?, model: String?): Boolean =
            maker?.trim().equals("vivo", true) && (brand?.trim().equals("vivo", true) || brand?.trim().equals("iQOO", true)) &&
                !model.isNullOrBlank() && !model.equals("unknown", true)

        fun decode(summary: Boolean, keys: Set<String>, get: (String) -> Any?): Long? {
            val key = if (summary) "step" else "can_step"
            // Ignore auxiliary metrics without reading them. Reject unfamiliar
            // error/status indicators rather than treating them as success.
            if (key !in keys || keys.any {
                    it != "ret_code" && it.contains(Regex("err|fail|status|code|success|result", RegexOption.IGNORE_CASE))
                }) return null
            if ("ret_code" in keys && number(get("ret_code")) != 0L) return null
            return number(get(key))
        }

        private fun number(value: Any?): Long? = when (value) {
            is Int -> value.toLong()
            is Long -> value
            else -> null
        }
    }

    suspend fun read(
        start: Long, end: Long,
        clock: () -> Long = System::currentTimeMillis,
        zone: () -> ZoneId = ZoneId::systemDefault,
        authorized: () -> String?,
        request: (summary: Boolean) -> Any?
    ): Long? = withTimeoutOrNull(timeoutMs) {
        suspendCancellableCoroutine { result ->
            // ContentResolver.call has no CancellationSignal. Keep one slot until Binder returns.
            Dispatchers.IO.dispatch(result.context, Runnable {
                if (!busy.compareAndSet(false, true)) {
                    result.resume(null)
                    return@Runnable
                }
                val answer = try {
                    val local = zone()
                    fun current(): Boolean {
                        val now = clock()
                        if (!result.isActive || end > now || end < now - 60_000L ||
                            start > end || local != zone()) return false
                        val time = Instant.ofEpochMilli(now).atZone(local)
                        return time.hour >= 4 &&
                            time.toLocalDate().atTime(4, 0).atZone(local).toInstant().toEpochMilli() == start
                    }
                    val owner = if (current()) authorized() else null
                    fun valid() = result.isActive && owner == authorized() && current()
                    if (owner != null && current() && number(request(false)) == 1L && valid()) {
                        number(request(true))?.takeIf { it in 0L..200_000L && valid() }
                    } else null
                } catch (_: Exception) {
                    null
                } finally {
                    busy.set(false)
                }
                result.resume(answer)
            })
        }
    }
}
