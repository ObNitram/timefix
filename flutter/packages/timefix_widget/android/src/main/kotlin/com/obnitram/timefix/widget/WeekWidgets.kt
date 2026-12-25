package com.obnitram.timefix.widget

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.util.Log
import android.util.SizeF
import android.widget.RemoteViews
import java.time.LocalDate
import java.time.ZonedDateTime
import java.time.temporal.ChronoUnit

/** The widgets on the home screen: which week each one shows, and when they are drawn. */
internal class WeekWidgets(private val context: Context) {
    private val store = WeekWidgetStore(context)
    private val provider = ComponentName(context, WeekWidgetProvider::class.java)

    /** Null on the few devices without widgets. */
    private val manager: AppWidgetManager? = context.getSystemService(AppWidgetManager::class.java)
    private val alarmManager = context.getSystemService(AlarmManager::class.java)

    /** Whether the launcher can add the widget when the app asks for it. */
    fun canPin(): Boolean = manager?.isRequestPinAppWidgetSupported == true

    fun pin(): Boolean = manager?.requestPinAppWidget(provider, null, null) == true

    /** Shows the weeks computed by the app. */
    fun update(json: String) {
        store.save(json)
        // Also when nothing changed: Android forgets the alarm when the user, or
        // the phone, stops the app, and the widgets may still show another day.
        drawAll()
    }

    fun drawAll() {
        val ids = ids()
        if (ids.isEmpty()) return
        planNext()
        ids.forEach(::draw)
    }

    private fun ids(): IntArray = manager?.getAppWidgetIds(provider) ?: IntArray(0)

    fun draw(id: Int) {
        val now = ZonedDateTime.now()
        val views = WeekWidgetViews(context, id, now)
        val snapshot = store.snapshot()
        val week = snapshot?.let { weekOf(id, it, now.toLocalDate()) }
        try {
            manager?.updateAppWidget(
                id, if (week == null) views.message() else forSizes(sizesOf(id)) { views.week(snapshot, week, it) })
        } catch (e: RuntimeException) {
            // The launcher or the system refused it: the widget stays as it was.
            Log.e(TAG, "Widget $id cannot be drawn", e)
        }
    }

    /** Shows the week before (-1) or after (1) the one of the widget [id]. */
    fun moveBy(id: Int, step: Int) {
        val today = LocalDate.now()
        val snapshot = store.snapshot()
        val shown = snapshot?.let { weekOf(id, it, today) }
        if (shown != null) {
            val week = snapshot.weeks.getOrNull(snapshot.weeks.indexOf(shown) + step)
            if (week != null) store.chooseWeek(id, week.start, today)
        }
        draw(id)
    }

    fun backToToday(id: Int) {
        store.forgetWeek(id)
        draw(id)
    }

    fun forget(id: Int) = store.forgetWeek(id)

    fun stop() = alarmManager.cancel(redraw())

    /** The chosen week, else the current one. Null when the snapshot is too old to hold it. */
    private fun weekOf(id: Int, snapshot: WeekSnapshot, today: LocalDate): Week? {
        val current = snapshot.weekOf(today) ?: return null
        return store.chosenWeek(id, today)?.let(snapshot::weekOf) ?: current
    }

    /**
     * The line of the current time moves and events end: draws the widgets
     * again at the next quarter of an hour, midnight being one of them. The
     * alarm does not wake the phone: it waits for the next time it is in use.
     */
    private fun planNext() {
        val now = ZonedDateTime.now()
        val at = now.truncatedTo(ChronoUnit.HOURS).plusMinutes((now.minute / 15 + 1) * 15L).toInstant().toEpochMilli()
        // Without the right to exact alarms, that the app has for the reminders,
        // Android 12 and later may be ten minutes late.
        if (Build.VERSION.SDK_INT < 31 || alarmManager.canScheduleExactAlarms()) {
            alarmManager.setExact(AlarmManager.RTC, at, redraw())
        } else {
            alarmManager.setWindow(AlarmManager.RTC, at, 60_000L, redraw())
        }
    }

    private fun redraw(): PendingIntent = PendingIntent.getBroadcast(
        context, 0, Intent(context, WeekWidgetProvider::class.java).setAction(WeekWidgetProvider.REDRAW),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

    /** One update for all the [sizes] of the widget: the launcher takes the one it needs when the phone is turned. */
    private fun forSizes(sizes: List<SizeF>, draw: (SizeF) -> RemoteViews): RemoteViews {
        if (sizes.size == 1) return draw(sizes.single())
        if (Build.VERSION.SDK_INT >= 31) return RemoteViews(sizes.associateWith(draw))
        val (portrait, landscape) = sizes
        return RemoteViews(draw(landscape), draw(portrait))
    }

    /** Sizes in dp, on a phone upright then on its side. */
    private fun sizesOf(id: Int): List<SizeF> {
        val options = manager?.getAppWidgetOptions(id) ?: Bundle.EMPTY
        if (Build.VERSION.SDK_INT >= 31) {
            @Suppress("DEPRECATION")
            val sizes = options.getParcelableArrayList<SizeF>(AppWidgetManager.OPTION_APPWIDGET_SIZES).orEmpty()
                .filter { it.width > 0 && it.height > 0 }.distinct().take(MAX_SIZES)
            if (sizes.isNotEmpty()) return sizes
        }
        fun option(name: String, default: Float) = options.getInt(name).takeIf { it > 0 }?.toFloat() ?: default
        val width = option(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, DEFAULT_WIDTH)
        val height = option(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, DEFAULT_HEIGHT)
        val portrait = SizeF(width, option(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, height))
        val landscape = SizeF(option(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, width), height)
        return listOf(portrait, landscape).distinct()
    }

    private companion object {
        /** Two sizes on a phone, four on one that folds. */
        const val MAX_SIZES = 4

        /** For the launchers that do not tell the size of a widget. */
        const val DEFAULT_WIDTH = 320f
        const val DEFAULT_HEIGHT = 320f
    }
}
