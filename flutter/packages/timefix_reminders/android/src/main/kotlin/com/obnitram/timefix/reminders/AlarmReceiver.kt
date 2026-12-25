package com.obnitram.timefix.reminders

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Alarms that fire, and the buttons of their notifications. */
class AlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val alarms = Alarms(context)
        val id = intent.getIntExtra(EXTRA_ID, 0)
        when (intent.action) {
            FIRE -> alarms.fire(id)
            STOP -> alarms.stop(id)
            SNOOZE -> alarms.snooze(id)
            DISMISS -> alarms.dismiss(id)
        }
    }

    internal companion object {
        const val FIRE = "com.obnitram.timefix.reminders.FIRE"
        const val STOP = "com.obnitram.timefix.reminders.STOP"
        const val SNOOZE = "com.obnitram.timefix.reminders.SNOOZE"
        const val DISMISS = "com.obnitram.timefix.reminders.DISMISS"
        private const val EXTRA_ID = "id"

        fun pending(context: Context, action: String, id: Int): PendingIntent =
            PendingIntent.getBroadcast(context, id, intent(context, action, id), AlarmNotifications.PENDING_FLAGS)

        fun isPending(context: Context, action: String, id: Int): Boolean = PendingIntent.getBroadcast(
            context, id, intent(context, action, id), PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE,
        ) != null

        private fun intent(context: Context, action: String, id: Int) =
            Intent(context, AlarmReceiver::class.java).setAction(action).putExtra(EXTRA_ID, id)
    }
}
