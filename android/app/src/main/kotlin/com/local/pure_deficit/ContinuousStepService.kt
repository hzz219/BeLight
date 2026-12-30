package com.local.pure_deficit

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import java.util.TimeZone
import java.util.UUID

class ContinuousStepService : Service(), SensorEventListener {
    private val main = Handler(Looper.getMainLooper())
    private var ledger: ContinuousLedger? = null
    private var receiver: BroadcastReceiver? = null
    private var action: PendingIntent? = null
    private val boot by lazy {
        val number = if (Build.VERSION.SDK_INT >= 24) runCatching {
            Settings.Global.getInt(contentResolver, Settings.Global.BOOT_COUNT, -1)
        }.getOrDefault(-1) else -1
        if (number >= 0) number.toString() else UUID.randomUUID().toString()
    }

    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        StepHost.attach(this, intent?.getLongExtra("generation", -1L) ?: -1L)
        return START_NOT_STICKY
    }

    private fun clock() = StepClock(System.currentTimeMillis(), SystemClock.elapsedRealtime(),
        TimeZone.getDefault().id, boot)

    @Suppress("DEPRECATION", "UnspecifiedRegisterReceiverFlag")
    internal fun listen(): String? {
        val sensor = counter() ?: return "unavailable"
        if (!allowed()) return "denied"
        val name = "$packageName.stop.${UUID.randomUUID()}"
        val stop = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (receiver === this && intent.action == name && StepHost.active(this@ContinuousStepService))
                    StepHost.stop(null)
            }
        }
        if (Build.VERSION.SDK_INT >= 33)
            registerReceiver(stop, IntentFilter(name), RECEIVER_NOT_EXPORTED)
        else registerReceiver(stop, IntentFilter(name))
        receiver = stop
        val button = PendingIntent.getBroadcast(this, 0, Intent(name).setPackage(packageName),
            PendingIntent.FLAG_IMMUTABLE)
        action = button
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(STEP_CHANNEL, "持续计步", NotificationManager.IMPORTANCE_LOW))
            Notification.Builder(this, STEP_CHANNEL)
        } else Notification.Builder(this).setPriority(Notification.PRIORITY_LOW)
        if (Build.VERSION.SDK_INT >= 31)
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        val notice = builder.setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle("本机计步中").setContentText("点按“停止计步”即可结束")
            .setVisibility(Notification.VISIBILITY_PRIVATE).setOngoing(true).setShowWhen(false)
            .setDeleteIntent(button).addAction(android.R.drawable.ic_media_pause, "停止计步", button)
            .build()
        if (Build.VERSION.SDK_INT >= 34)
            startForeground(14104, notice, ServiceInfo.FOREGROUND_SERVICE_TYPE_HEALTH)
        else startForeground(14104, notice)
        ledger = ContinuousLedger(clock())
        if (!getSystemService(SensorManager::class.java).registerListener(
                this, sensor, SensorManager.SENSOR_DELAY_NORMAL, main)) return "failed"
        main.postDelayed(audit, 30_000)
        return null
    }

    // Does not wake a sleeping device. Also catch notification settings changes while stationary.
    private val audit = object : Runnable {
        override fun run() {
            if (!StepHost.active(this@ContinuousStepService)) return
            if (runCatching { read() }.isFailure) StepHost.stop(null)
            else main.postDelayed(this, 30_000)
        }
    }

    internal fun read(): StepReply {
        if (!allowed()) throw SecurityException()
        return checkNotNull(ledger).snapshot(clock())
    }

    override fun onSensorChanged(event: SensorEvent) {
        if (!StepHost.active(this)) return
        try {
            if (!allowed()) return StepHost.stop(null)
            val value = event.values.first()
            check(value.isFinite() && value >= 0 && value.toLong().toFloat() == value)
            ledger?.sample(value.toLong(), event.timestamp, clock())
        } catch (_: Exception) {
            StepHost.stop(null)
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    @Suppress("DEPRECATION")
    internal fun release() {
        main.removeCallbacksAndMessages(null)
        ledger = null
        runCatching { getSystemService(SensorManager::class.java).unregisterListener(this) }
        receiver?.let { runCatching { unregisterReceiver(it) } }
        receiver = null
        action?.cancel()
        action = null
        stopForeground(true)
        stopSelf()
    }

    override fun onDestroy() {
        if (StepHost.active(this)) StepHost.stop(null)
        super.onDestroy()
    }
}