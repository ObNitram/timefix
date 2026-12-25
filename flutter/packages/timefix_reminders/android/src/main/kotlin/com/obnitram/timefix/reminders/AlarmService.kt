package com.obnitram.timefix.reminders

import android.annotation.SuppressLint
import android.app.Notification
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.Settings
import android.util.Log

/**
 * Plays the sound and the vibration of the alarms that ring, however many,
 * until the last one is answered or expires. What rings is read from
 * [AlarmStore]: a service killed by the system starts again where it was.
 */
class AlarmService : Service() {
    private val handler = Handler(Looper.getMainLooper())
    private val checkUnanswered = Runnable(::expireUnanswered)
    private val audio by lazy { getSystemService(AudioManager::class.java) }
    private val focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
        .setAudioAttributes(AlarmNotifications.ALARM_AUDIO)
        .build()
    private var player: MediaPlayer? = null
    private var sounding = false

    private var lastStartId = 0

    /** Id of the notification the service shows; 0 while it shows none. */
    private var foregroundId = 0

    /** Other alarms already in the notification shade. */
    private val shown = mutableSetOf<Int>()

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        running = this
        lastStartId = startId
        // Each start requires a call to startForeground().
        update(started = true)
        return START_STICKY
    }

    override fun onDestroy() {
        if (running === this) running = null
        silence()
        handler.removeCallbacks(checkUnanswered)
        wakeLock?.release()
        super.onDestroy()
    }

    private fun update(started: Boolean = false) {
        val store = AlarmStore(this)
        val options = store.options
        val notifications = AlarmNotifications(this, options)
        val ringing = store.ringing
        val first = ringing.firstOrNull()
        if (first == null) {
            // Stopped before the service was ready.
            if (foregroundId == 0) goForeground(PLACEHOLDER_ID, notifications.placeholder())
            return finish()
        }
        if (started || foregroundId != first.id) {
            if (!goForeground(first.id, notifications.ringing(first))) {
                ringing.forEach(notifications::showLoud)
                return finish()
            }
        }
        shown.retainAll(ringing.map { it.id }.toSet())
        for (alarm in ringing.drop(1)) if (shown.add(alarm.id)) notifications.showRinging(alarm)

        stayAwake(this, options.autoStopMs + 60_000)
        if (!sounding) startSounding(options)
        val left = ringing.minOf { it.since } + options.autoStopMs - System.currentTimeMillis()
        handler.removeCallbacks(checkUnanswered)
        // Bounded: the clock of the phone may change while it rings.
        handler.postDelayed(checkUnanswered, left.coerceIn(0, options.autoStopMs))
    }

    private fun expireUnanswered() {
        val store = AlarmStore(this)
        val oldest = store.ringing.minOfOrNull { it.since } ?: return
        val alarms = Alarms(this)
        // Alarms that started together expire together.
        store.ringing.filter { it.since - oldest < 1_000 }.forEach { alarms.expire(it.id) }
    }

    private fun goForeground(id: Int, notification: Notification): Boolean = try {
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(id, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SYSTEM_EXEMPTED)
        } else {
            startForeground(id, notification)
        }
        foregroundId = id
        true
    } catch (e: RuntimeException) {
        Log.e(TAG, "The alarm service may not run in the foreground", e)
        false
    }

    private fun finish() {
        silence()
        handler.removeCallbacks(checkUnanswered)
        running = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        foregroundId = 0
        shown.clear()
        // Does nothing when another alarm is about to start the service.
        stopSelfResult(lastStartId)
    }

    // -------------------------------------------------------------------------
    // Sound and vibration
    // -------------------------------------------------------------------------

    private fun startSounding(options: AlarmOptions) {
        sounding = true
        audio.requestAudioFocus(focus)
        val classic = bundled(R.raw.timefix_alarm_classic)
        val chosen = when (options.sound) {
            "classic" -> classic
            "digital" -> bundled(R.raw.timefix_alarm_digital)
            "gentle" -> bundled(R.raw.timefix_alarm_gentle)
            else -> Settings.System.DEFAULT_ALARM_ALERT_URI
        }
        // The system sound may be missing or unreadable, never the bundled one.
        if (!play(chosen, fallback = classic)) play(classic, fallback = null)
        if (options.vibrate) vibrate()
    }

    private fun bundled(resource: Int): Uri = Uri.parse("android.resource://$packageName/$resource")

    private fun play(sound: Uri, fallback: Uri?): Boolean {
        val next = MediaPlayer()
        try {
            next.setAudioAttributes(AlarmNotifications.ALARM_AUDIO)
            next.setDataSource(this, sound)
            next.isLooping = true
            next.setOnErrorListener { failed, what, extra ->
                Log.w(TAG, "Alarm sound interrupted ($what, $extra)")
                if (player === failed) {
                    failed.release()
                    player = null
                    if (fallback != null) play(fallback, fallback = null)
                }
                true
            }
            next.prepare()
            // In a call, the phone is at the user's ear.
            val inCall = audio.mode == AudioManager.MODE_IN_CALL || audio.mode == AudioManager.MODE_IN_COMMUNICATION
            if (inCall) next.setVolume(IN_CALL_VOLUME, IN_CALL_VOLUME)
            next.start()
            player = next
            return true
        } catch (e: Exception) {
            Log.w(TAG, "Alarm sound $sound cannot be played", e)
            next.release()
            return false
        }
    }

    private fun vibrator(): Vibrator = if (Build.VERSION.SDK_INT >= 31) {
        getSystemService(VibratorManager::class.java).defaultVibrator
    } else {
        getSystemService(Vibrator::class.java)
    }

    private fun vibrate() {
        val effect = VibrationEffect.createWaveform(longArrayOf(0, 800, 700), 0)
        if (Build.VERSION.SDK_INT >= 33) {
            vibrator().vibrate(effect, VibrationAttributes.createForUsage(VibrationAttributes.USAGE_ALARM))
        } else {
            @Suppress("DEPRECATION")
            vibrator().vibrate(effect, AlarmNotifications.ALARM_AUDIO)
        }
    }

    private fun silence() {
        if (!sounding) return
        sounding = false
        player?.release()
        player = null
        vibrator().cancel()
        audio.abandonAudioFocusRequest(focus)
    }

    internal companion object {
        /** Ids of alarms are above 100 (see `testAlertIds` in Dart). */
        private const val PLACEHOLDER_ID = 1
        private const val IN_CALL_VOLUME = 0.2f

        /** The service in this process, to update it without starting it. */
        @SuppressLint("StaticFieldLeak")
        private var running: AlarmService? = null

        private var wakeLock: PowerManager.WakeLock? = null

        val isRunning get() = running != null

        /** False when Android refuses: only exact alarms may start it. */
        fun start(context: Context): Boolean = try {
            // The phone could fall asleep before the service takes over.
            stayAwake(context, 10_000)
            context.startForegroundService(Intent(context, AlarmService::class.java))
            true
        } catch (e: RuntimeException) {
            Log.w(TAG, "The alarm service cannot start", e)
            false
        }

        /** Takes into account alarms that were answered. */
        fun refresh() {
            running?.update()
        }

        private fun stayAwake(context: Context, ms: Long) {
            val lock = wakeLock ?: context.getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "timefix:alarm")
                .apply { setReferenceCounted(false) }
                .also { wakeLock = it }
            lock.acquire(ms)
        }
    }
}
