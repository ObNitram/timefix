package com.obnitram.timefix.reminders

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.media.AudioAttributes
import android.net.Uri
import android.os.Build
import android.provider.Settings

/** Notifications of the alarms that ring, and of those nobody answered. */
internal class AlarmNotifications(private val context: Context, private val options: AlarmOptions) {
    private val manager = context.getSystemService(NotificationManager::class.java)

    fun createChannels() {
        // The sound and the vibration come from AlarmService.
        createAlarmChannel(RINGING, sound = null)
        manager.createNotificationChannel(
            NotificationChannel(MISSED, options.text("channelMissed"), NotificationManager.IMPORTANCE_LOW).apply {
                description = options.text("channelMissedDescription")
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            },
        )
    }

    private fun createAlarmChannel(id: String, sound: Uri?) = manager.createNotificationChannel(
        NotificationChannel(id, options.text("channelAlarm"), NotificationManager.IMPORTANCE_HIGH).apply {
            description = options.text("channelAlarmDescription")
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            setSound(sound, if (sound == null) null else ALARM_AUDIO)
            enableVibration(sound != null)
        },
    )

    /** False when the user blocked the notifications of the app or of its alarms. */
    fun canRing(): Boolean = manager.areNotificationsEnabled() &&
        manager.getNotificationChannel(RINGING)?.importance != NotificationManager.IMPORTANCE_NONE

    fun isShown(id: Int): Boolean = manager.activeNotifications.any { it.id == id && it.tag == null }

    fun cancel(id: Int) = manager.cancel(id)

    /** The notification of [alarm] while [AlarmService] rings. */
    fun ringing(alarm: Alarm): Notification = ringing(alarm, RINGING)

    fun showRinging(alarm: Alarm) = manager.notify(alarm.id, ringing(alarm))

    /** Rings by itself, for want of the service. */
    fun showLoud(alarm: Alarm) {
        createAlarmChannel(LOUD, Settings.System.DEFAULT_ALARM_ALERT_URI)
        val notification = ringing(alarm, LOUD)
        notification.flags = notification.flags or Notification.FLAG_INSISTENT
        manager.notify(alarm.id, notification)
    }

    /**
     * Required to start the service, even when the alarm was stopped in the
     * meantime: shown for an instant.
     */
    fun placeholder(): Notification = builder(RINGING, options.text("hidden"), null, System.currentTimeMillis()).build()

    /** Silently lists the [alarms] that rang in vain or could not ring. */
    fun showMissed(alarms: List<Alarm>) {
        if (alarms.size > MAX_MISSED_ONE_BY_ONE) return showMissedTogether(alarms.sortedBy { it.at })
        for (alarm in alarms) {
            val text = listOf(options.text("missed"), alarm.body).filter { it.isNotEmpty() }.joinToString(" · ")
            // Opens the event: nothing rings any more.
            val payload = alarm.payloadWith("rem:", "t" to "push")
            val notification = redactable(alarm.title, text) { title, body ->
                builder(MISSED, title, body, alarm.at)
                    .setAutoCancel(true)
                    .setContentIntent(open(alarm.id, payload))
            }
            manager.notify(TAG_MISSED, alarm.id, notification)
        }
    }

    private fun showMissedTogether(alarms: List<Alarm>) {
        val lines = Notification.InboxStyle()
        for (alarm in alarms) lines.addLine(alarm.title)
        val notification = redactable(options.text("missedMany"), alarms.joinToString { it.title }) { title, body ->
            builder(MISSED, title, body, alarms.last().at)
                .setNumber(alarms.size)
                .setAutoCancel(true)
                .setContentIntent(PendingIntent.getActivity(context, 0, launchIntent(context), PENDING_FLAGS))
                .apply { if (body != null) setStyle(lines) }
        }
        manager.notify(TAG_MISSED, 0, notification)
    }

    private fun ringing(alarm: Alarm, channel: String): Notification {
        val open = open(alarm.id, alarm.payload)
        val icon = Icon.createWithResource(context, R.drawable.ic_stat_reminder)
        fun action(label: String, action: String) =
            Notification.Action.Builder(icon, options.text(label), AlarmReceiver.pending(context, action, alarm.id))
                .build()
        return redactable(alarm.title, alarm.body) { title, body ->
            builder(channel, title, body, alarm.at)
                .setCategory(Notification.CATEGORY_ALARM)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setContentIntent(open)
                .setFullScreenIntent(open, true)
                .setDeleteIntent(AlarmReceiver.pending(context, AlarmReceiver.DISMISS, alarm.id))
                .addAction(action("snooze", AlarmReceiver.SNOOZE))
                .addAction(action("stop", AlarmReceiver.STOP))
                .apply {
                    if (channel == LOUD) setTimeoutAfter(options.autoStopMs)
                    // Android may otherwise wait 10 seconds before showing it.
                    if (Build.VERSION.SDK_INT >= 31) {
                        setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
                    }
                }
        }
    }

    /** Hides [title] and [text] on the lock screen when the settings say so. */
    private fun redactable(
        title: String,
        text: String,
        build: (title: String, text: String?) -> Notification.Builder,
    ): Notification {
        val notification = build(title, text)
        if (options.showDetails) return notification.setVisibility(Notification.VISIBILITY_PUBLIC).build()
        return notification.setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(build(options.text("hidden"), null).build())
            .build()
    }

    private fun builder(channel: String, title: String, text: String?, at: Long) =
        Notification.Builder(context, channel)
            .setSmallIcon(R.drawable.ic_stat_reminder)
            .setContentTitle(title)
            .setContentText(text)
            .setWhen(at)
            .setShowWhen(true)

    /** Same intent as flutter_local_notifications, which hands it to Dart. */
    private fun open(id: Int, payload: String): PendingIntent {
        val intent = launchIntent(context)
            .setAction("SELECT_NOTIFICATION")
            .putExtra("notificationId", id)
            .putExtra("payload", payload)
        return PendingIntent.getActivity(context, id, intent, PENDING_FLAGS)
    }

    companion object {
        /** The activity trusts the notifications of "timefix_ring_…" channels. */
        private const val RINGING = "timefix_ring_alarm_v2"
        private const val LOUD = "timefix_ring_alarm_loud_v2"
        private const val MISSED = "timefix_missed_v1"
        private const val TAG_MISSED = "missed"
        private const val MAX_MISSED_ONE_BY_ONE = 3

        const val PENDING_FLAGS = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE

        val ALARM_AUDIO: AudioAttributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_ALARM)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()

        fun launchIntent(context: Context): Intent =
            context.packageManager.getLaunchIntentForPackage(context.packageName)
                ?: Intent(Intent.ACTION_MAIN).setPackage(context.packageName)
    }
}
