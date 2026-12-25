package com.obnitram.timefix.reminders

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log

/**
 * The alarms of the app: planned with AlarmManager, rung by [AlarmService].
 *
 * The sound of a notification stops as soon as the shade is opened, the volume
 * is changed or another notification makes a sound; a service keeps ringing
 * until the user answers. When, what and for how long comes from Dart.
 */
class Alarms(context: Context) {
    private val context = context.applicationContext
    private val store = AlarmStore(this.context)
    private val alarmManager = this.context.getSystemService(AlarmManager::class.java)
    private val notifications get() = AlarmNotifications(context, store.options)
    private val canBeExact get() = Build.VERSION.SDK_INT < 31 || alarmManager.canScheduleExactAlarms()

    internal fun plan(options: AlarmOptions, alarms: List<Alarm>) {
        store.options = options
        notifications.createChannels()
        plan(alarms)
    }

    private fun plan(alarms: List<Alarm>) {
        val ids = alarms.map { it.id }.toSet()
        store.planned = store.planned.filter { it.id !in ids } + alarms
        alarms.forEach(::arm)
    }

    private fun arm(alarm: Alarm) {
        val fire = AlarmReceiver.pending(context, AlarmReceiver.FIRE, alarm.id)
        if (canBeExact) {
            val show = PendingIntent.getActivity(
                context, 0, AlarmNotifications.launchIntent(context), AlarmNotifications.PENDING_FLAGS)
            alarmManager.setAlarmClock(AlarmManager.AlarmClockInfo(alarm.at, show), fire)
        } else {
            alarmManager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, alarm.at, fire)
        }
    }

    internal fun fire(id: Int) {
        val alarm = store.planned.find { it.id == id }
        if (alarm == null) {
            Log.w(TAG, "Unknown alarm $id")
            return
        }
        val now = System.currentTimeMillis()
        val late = now - alarm.at
        Log.i(TAG, "Alarm $id fires ($late ms late)")
        store.planned -= alarm
        // Without the right to exact alarms, the system itself is late.
        val accepted = if (canBeExact) 0L else INEXACT_DELAY_MS
        when {
            // The phone was off or its clock was changed.
            late > maxOf(store.options.autoStopMs, accepted) -> notifications.showMissed(listOf(alarm))
            !notifications.canRing() -> Log.w(TAG, "Alarm $id stays silent: its notifications are blocked")
            else -> {
                val ringing = alarm.copy(since = now)
                store.ringing += ringing
                if (!AlarmService.start(context)) notifications.showLoud(ringing)
            }
        }
    }

    /** Stops the alarm [id], or forgets it when it is only planned. */
    internal fun stop(id: Int) {
        AlarmReceiver.pending(context, AlarmReceiver.FIRE, id).let {
            alarmManager.cancel(it)
            it.cancel()
        }
        if (store.planned.any { it.id == id }) store.planned = store.planned.filter { it.id != id }
        end(id)
    }

    internal fun snooze(id: Int) {
        val alarm = end(id) ?: return
        val at = System.currentTimeMillis() + store.options.snoozeMs
        val again = alarm.copy(
            id = alarm.snoozeId,
            at = at,
            payload = alarm.payloadWith("ring:", "id" to alarm.snoozeId, "f" to at),
            since = 0,
        )
        store.snoozed += again
        plan(listOf(again))
    }

    /** Its notification was swiped away, or removed by its own time limit. */
    internal fun dismiss(id: Int) {
        val since = store.ringing.find { it.id == id }?.since ?: return
        val unanswered = System.currentTimeMillis() - since >= store.options.autoStopMs
        if (unanswered) expire(id) else stop(id)
    }

    /** Stops the alarm [id], which nobody answered, leaving a silent notification. */
    internal fun expire(id: Int) {
        val alarm = end(id) ?: return
        Log.i(TAG, "Alarm $id was not answered")
        notifications.showMissed(listOf(alarm))
    }

    /** No longer ringing, for whatever reason. Null when it was not ringing. */
    private fun end(id: Int): Alarm? {
        val alarm = store.ringing.find { it.id == id }
        if (alarm != null) {
            store.ringing -= alarm
            AlarmService.refresh()
        }
        notifications.cancel(id)
        return alarm
    }

    /**
     * The alarms that ring now. Those whose process was killed for good are
     * reported as missed.
     */
    internal fun ringing(): List<Alarm> {
        val now = System.currentTimeMillis()
        val (alive, dead) = store.ringing.partition {
            AlarmService.isRunning || notifications.isShown(it.id) || now - it.since < SERVICE_START_MS
        }
        if (dead.isNotEmpty()) {
            store.ringing = alive
            notifications.showMissed(dead)
        }
        return alive
    }

    internal fun takeSnoozed(): List<Alarm> = store.snoozed.also { if (it.isNotEmpty()) store.snoozed = emptyList() }

    /** Alarms are dropped when the app is force-stopped. */
    internal fun isArmed(id: Int): Boolean =
        store.planned.any { it.id == id } && AlarmReceiver.isPending(context, AlarmReceiver.FIRE, id)

    /**
     * Plans the alarms again after a restart of the phone or an update of the
     * app, which drop them. Those that could not ring are listed, together
     * with the [otherMissed] reminders of the app.
     */
    fun restore(otherMissed: List<Alarm>) {
        notifications.createChannels()
        ringing()
        val now = System.currentTimeMillis()
        val (missed, coming) = store.planned.partition { now - it.at > store.options.autoStopMs }
        Log.i(TAG, "${coming.size} alarms planned again, ${missed.size} missed")
        store.planned = coming
        coming.forEach(::arm)
        val all = missed + otherMissed
        if (all.isNotEmpty()) notifications.showMissed(all)
    }

    private companion object {
        /** Time for the service to start after an alarm fired. */
        const val SERVICE_START_MS = 10_000L

        /** Longest delay of an alarm that is not exact. */
        const val INEXACT_DELAY_MS = 3_600_000L
    }
}
