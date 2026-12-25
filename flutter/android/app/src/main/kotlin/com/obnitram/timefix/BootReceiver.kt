package com.obnitram.timefix

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequest
import androidx.work.WorkManager
import com.dexterous.flutterlocalnotifications.ScheduledNotificationBootReceiver
import com.obnitram.timefix.reminders.Alarm
import com.obnitram.timefix.reminders.Alarms
import dev.fluttercommunity.workmanager.BackgroundWorker
import dev.fluttercommunity.workmanager.buildTaskInputData
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/**
 * Schedules the reminders again when Android forgets them (restart, update of
 * the app), and their texts when the time zone or the language changes. The
 * Dart task also computes the week of the home-screen widget again.
 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_TIMEZONE_CHANGED, Intent.ACTION_LOCALE_CHANGED -> return rescheduleInDart(context)
        }
        try {
            Alarms(context).restore(takeOutdated(context))
        } catch (e: Exception) {
            Log.e(TAG, "Alarms cannot be restored", e)
        }
        ScheduledNotificationBootReceiver().onReceive(context, intent)
    }

    /**
     * Removes from the notifications of flutter_local_notifications those that
     * should have been shown a while ago: the plugin would show them all at
     * once, some of them full screen.
     */
    private fun takeOutdated(context: Context): List<Alarm> {
        val prefs = context.getSharedPreferences(NOTIFICATIONS, Context.MODE_PRIVATE)
        val all = JSONArray(prefs.getString(NOTIFICATIONS, null) ?: return emptyList())
        val limit = System.currentTimeMillis() - MAX_LATE_MS
        val coming = JSONArray()
        val outdated = mutableListOf<Alarm>()
        for (i in 0 until all.length()) {
            val notification = all.getJSONObject(i)
            val payload = notification.optString("payload")
            val alert = alertOf(payload)
            val at = alert?.optLong("f") ?: 0L
            if (alert == null || at == 0L || at >= limit) {
                coming.put(notification)
                continue
            }
            val id = notification.getInt("id")
            outdated += Alarm(id, at, alert.optString("title"), alert.optString("body"), payload, snoozeId = id)
        }
        if (outdated.isNotEmpty()) prefs.edit().putString(NOTIFICATIONS, coming.toString()).commit()
        return outdated
    }

    /** The reminder described by "ring:{json}" or "rem:{json}". */
    private fun alertOf(payload: String): JSONObject? = try {
        JSONObject(payload.substringAfter(':')).getJSONObject("a")
    } catch (e: JSONException) {
        null
    }

    /**
     * The notifications are already written: their hours, like all-day events,
     * depend on the time zone, and their words on the language. A task already
     * at work is not stopped: it may be in the middle of moving the alarms.
     */
    private fun rescheduleInDart(context: Context) {
        val request = OneTimeWorkRequest.Builder(BackgroundWorker::class.java)
            .setInputData(buildTaskInputData(RESCHEDULE, null))
            .build()
        WorkManager.getInstance(context).enqueueUniqueWork(RESCHEDULE, ExistingWorkPolicy.APPEND_OR_REPLACE, request)
    }

    private companion object {
        const val TAG = "TimefixBoot"

        /** File and key of flutter_local_notifications. */
        const val NOTIFICATIONS = "scheduled_notifications"
        const val MAX_LATE_MS = 15 * 60_000L

        /** `rescheduleTask` in background_refresh.dart. */
        const val RESCHEDULE = "com.obnitram.timefix.reschedule"
    }
}
