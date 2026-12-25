package com.obnitram.timefix.widget

import android.appwidget.AppWidgetManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import java.util.concurrent.Executors

/**
 * Tells [WeekWidgets] when the launcher, the user or the clock ask for something.
 *
 * Not an AppWidgetProvider: since Android 14 it may answer one message by two
 * more calls of [onReceive], which would end after the message.
 */
class WeekWidgetProvider : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val pending: PendingResult? = goAsync()
        inBackground {
            try {
                handle(WeekWidgets(context), intent)
            } finally {
                pending?.finish()
            }
        }
    }

    private fun handle(widgets: WeekWidgets, intent: Intent) {
        val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
        when (intent.action) {
            PREVIOUS -> widgets.moveBy(id, -1)
            NEXT -> widgets.moveBy(id, 1)
            TODAY -> widgets.backToToday(id)
            // The first one: a new widget, or a restart of the phone, which forgot the alarm.
            AppWidgetManager.ACTION_APPWIDGET_UPDATE, AppWidgetManager.ACTION_APPWIDGET_RESTORED,
            // The setting of the 12 or 24-hour clock is announced like a change of time.
            REDRAW, Intent.ACTION_TIME_CHANGED, Intent.ACTION_TIMEZONE_CHANGED, Intent.ACTION_LOCALE_CHANGED,
            Intent.ACTION_MY_PACKAGE_REPLACED -> widgets.drawAll()
            AppWidgetManager.ACTION_APPWIDGET_OPTIONS_CHANGED -> widgets.draw(id)
            AppWidgetManager.ACTION_APPWIDGET_DELETED -> widgets.forget(id)
            AppWidgetManager.ACTION_APPWIDGET_DISABLED -> widgets.stop()
        }
    }

    internal companion object {
        const val PREVIOUS = "com.obnitram.timefix.widget.PREVIOUS"
        const val NEXT = "com.obnitram.timefix.widget.NEXT"
        const val TODAY = "com.obnitram.timefix.widget.TODAY"
        const val REDRAW = "com.obnitram.timefix.widget.REDRAW"

        private val worker = Executors.newSingleThreadExecutor()

        /** One thing at a time, off the main thread: the app may be drawing on it. */
        fun inBackground(work: () -> Unit) = worker.execute(work)
    }
}
