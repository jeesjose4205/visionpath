package com.example.visionpath

import android.Manifest
import android.app.*
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.*
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import kotlin.math.abs
import kotlin.math.sqrt

/** Explicitly enabled, user-visible motion monitoring. Only a confirmation may follow detection. */
class FallMonitorService : Service(), SensorEventListener {
    companion object {
        const val MONITOR = "visionpath_motion"
        const val ALERT = "visionpath_motion_alert"
        const val EVENT = 9122

        var onCancelled: ((Long) -> Unit)? = null
        fun pending(context: Context): Long = context.getSharedPreferences("motion", MODE_PRIVATE).getLong("event", 0)
        fun claim(context: Context, id: Long): Boolean {
            if (id <= 0 || pending(context) != id) return false
            val saved = context.getSharedPreferences("motion", MODE_PRIVATE).edit().remove("event").commit()
            if (saved) context.getSystemService(NotificationManager::class.java).cancel(EVENT)
            return saved
        }
        var onEvent: (() -> Unit)? = null
        var running = false
            private set

        fun available(context: Context): Boolean {
            val sensors = context.getSystemService(SENSOR_SERVICE) as SensorManager
            return listOf(Sensor.TYPE_ACCELEROMETER, Sensor.TYPE_GYROSCOPE).all { sensors.getDefaultSensor(it) != null }
        }

        private fun warningChannel(context: Context): String {
            val prefs = context.getSharedPreferences("FlutterSharedPreferences",MODE_PRIVATE)
            return ALERT + "_" + prefs.getBoolean("flutter.setting.fallSound",true) + "_" + prefs.getBoolean("flutter.setting.fallVibrate",true)
        }

        fun canNotify(context: Context): Boolean {
            val manager = context.getSystemService(NOTIFICATION_SERVICE) as NotificationManager
            if (Build.VERSION.SDK_INT >= 33 && context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) return false
            if (Build.VERSION.SDK_INT >= 24 && !manager.areNotificationsEnabled()) return false
            return Build.VERSION.SDK_INT < 26 || listOf(MONITOR, warningChannel(context)).none {
                manager.getNotificationChannel(it)?.importance == NotificationManager.IMPORTANCE_NONE
            }
        }

        fun consume(context: Context): Boolean {
            val prefs = context.getSharedPreferences("motion", MODE_PRIVATE)
            val time = prefs.getLong("event", 0)
            prefs.edit().remove("event").apply()
            (context.getSystemService(NOTIFICATION_SERVICE) as NotificationManager).cancel(EVENT)
            return time > 0 && System.currentTimeMillis() - time in 0..60_000L
        }
    }

    private lateinit var sensors: SensorManager
    private lateinit var manager: NotificationManager
    private var wakeLock: PowerManager.WakeLock? = null
    private val handler = android.os.Handler(android.os.Looper.getMainLooper())
    private var allowAuto = false
    private lateinit var dispatch: FallSmsDispatch
    private var dispatchWake: PowerManager.WakeLock? = null
    private lateinit var workflow: FallSmsWorkflow
    private var seconds = 30
    private var free = 0L
    private var impact = 0L
    private var gyro = 0L
    private var angle = 0.0
    private var quiet = 0
    private var cooldown = 0L
    private var threshold = 22.0

    override fun onCreate() {
        super.onCreate()
        dispatch = FallSmsDispatch(this)
        workflow = FallSmsWorkflow({ claim(this, it) }, { allowAuto && running && dispatch.autoAllowed() },
            dispatch::contact, { dispatch.permission(Manifest.permission.SEND_SMS) }, dispatch::locate, dispatch::send, dispatch::report)
        sensors = getSystemService(SENSOR_SERVICE) as SensorManager
        manager = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(NotificationChannel(MONITOR, "Motion monitoring", NotificationManager.IMPORTANCE_LOW))
            manager.createNotificationChannel(NotificationChannel(ALERT, "Possible phone drop", NotificationManager.IMPORTANCE_HIGH))
        }
    }

    private fun notification(alert: Boolean): Notification {
        val intent = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        val pending = PendingIntent.getActivity(this, 12, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val prefs = getSharedPreferences("FlutterSharedPreferences",MODE_PRIVATE)
        val sound = prefs.getBoolean("flutter.setting.fallSound",true)
        val vibration = prefs.getBoolean("flutter.setting.fallVibrate",true)
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            val channel = if (alert) warningChannel(this) else MONITOR
            if (alert) {
                val warning = NotificationChannel(channel,"Drop warning (sound $sound, vibration $vibration)",NotificationManager.IMPORTANCE_HIGH)
                if (!sound) warning.setSound(null,null)
                warning.enableVibration(vibration)
                manager.createNotificationChannel(warning)
            }
            Notification.Builder(this, channel)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this).setDefaults(if (!alert) 0 else (if(sound) Notification.DEFAULT_SOUND else 0) or (if(vibration) Notification.DEFAULT_VIBRATE else 0))
        }
        if (alert) {
            val id = pending(this)
            val cancel = Intent(this, FallMonitorService::class.java).setAction("cancel").putExtra("event", id)
            cancel.data = android.net.Uri.parse("visionpath:fall/$id")
            val action = PendingIntent.getService(this, 13, cancel, PendingIntent.FLAG_IMMUTABLE)
            builder.addAction(android.R.drawable.ic_menu_close_clear_cancel, "I am okay. Cancel", action)
            if (Build.VERSION.SDK_INT >= 24) builder.setWhen(id + seconds * 1000L).setShowWhen(true).setUsesChronometer(true).setChronometerCountDown(true)
        }
        return builder.setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle(if (alert) "Possible fall or phone drop" else "VisionPath motion monitoring")
            .setContentText(if (alert) "Tap to open emergency confirmation." else "To stop, turn off monitoring in Fall Detection settings.")
            .setPriority(if (alert) Notification.PRIORITY_HIGH else Notification.PRIORITY_LOW)
            .setContentIntent(pending).setAutoCancel(false).setOngoing(!alert).build()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == "cancel") {
            val id = intent.getLongExtra("event", 0)
            if (claim(this, id)) onCancelled?.invoke(id)
            if (!running) stopSelf()
            return START_NOT_STICKY
        }
        val auto = intent?.getBooleanExtra("allowAuto", false) ?: false
        val countdown = intent?.getIntExtra("countdown", 30) ?: 30
        if (running && (auto != allowAuto || countdown != seconds)) {
            val id = pending(this)
            if (claim(this, id)) onCancelled?.invoke(id)
        }
        allowAuto = auto
        seconds = intent?.getIntExtra("countdown", 30) ?: 30
        if (Build.VERSION.SDK_INT >= 29) {
            val base = if (Build.VERSION.SDK_INT >= 34) android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0
            val type = if (auto && dispatch.locationAllowed()) base or android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION else base
            try { startForeground(9121, notification(false), type) }
            catch (_: SecurityException) { startForeground(9121, notification(false), base) }
        } else startForeground(9121, notification(false))
        threshold = when(intent?.getStringExtra("sensitivity")) {
            "high" -> 18.0
            "low" -> 26.0
            else -> 22.0
        }
        if (!canNotify(this)) { stopSelf(); return START_NOT_STICKY }
        if (!running) {
            val both = listOf(Sensor.TYPE_ACCELEROMETER, Sensor.TYPE_GYROSCOPE).map { type ->
                sensors.getDefaultSensor(type, true) ?: sensors.getDefaultSensor(type)
            }
            if (both.any { it == null } || !both.all { sensors.registerListener(this, it, 50_000) }) {
                stopSelf()
                return START_NOT_STICKY
            }
            if (both.any { it?.isWakeUpSensor == false }) {
                val power = getSystemService(POWER_SERVICE) as PowerManager
                wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "VisionPath:motion").also { it.acquire() }
            }
            running = true
        }
        return START_NOT_STICKY
    }

    override fun onSensorChanged(event: SensorEvent) {
        val t = event.timestamp / 1_000_000
        val v = event.values
        val magnitude = sqrt((v[0]*v[0]+v[1]*v[1]+v[2]*v[2]).toDouble())
        if (!magnitude.isFinite() || t < cooldown) return
        if (event.sensor.type == Sensor.TYPE_GYROSCOPE) {
            if (free > 0 && t-gyro in 1..200L) angle += magnitude*(t-gyro)/1000
            gyro = t
            return
        }
        if (impact != 0L) {
            if (t-impact > 4000) { reset(); return }
            quiet = if (abs(magnitude-9.81) < 2) quiet+1 else 0
            if (t-impact >= 1000 && quiet >= 10 && angle >= .5) {
                reset()
                cooldown = t+30_000
                possibleDrop()
            }
        } else {
            if (free > 0 && t-free > 900) reset()
            if (free == 0L && magnitude < 4) free = t
            if (free > 0 && magnitude > threshold) impact = t
        }
    }

    internal fun possibleDrop() {
        val id = System.currentTimeMillis()
        if (pending(this) > id - 65000) return
        getSharedPreferences("motion", MODE_PRIVATE).edit().putLong("event", id).apply()
        dispatchWake = getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "VisionPath:emergency-countdown")
            .also { it.acquire((seconds + 12) * 1000L) }
        handler.postDelayed({
            if (pending(this) == id) {
                workflow.expire(id)
                onCancelled?.invoke(id) // Close an attached confirmation after native resolution.
            }
        }, seconds * 1000L)
        manager.notify(EVENT,notification(true))
        onEvent?.invoke()
    }

    private fun reset() { free=0; impact=0; angle=0.0; quiet=0 }
    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
    override fun onBind(intent: Intent?): IBinder? = null
    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        running = false
        dispatch.stop()
        val unfinished = pending(this)
        if (claim(this, unfinished)) dispatch.report(unfinished, "Monitoring interrupted before dispatch.")
        dispatchWake?.let { if (it.isHeld) it.release() }
        sensors.unregisterListener(this)
        wakeLock?.let { if (it.isHeld) it.release() }
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }
}
