package com.obnitram.timefix.widget

import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.os.Bundle
import java.util.concurrent.Executors

/** Tells [WeekWidgets] when the launcher, the user or the clock ask for something. */
class WeekWidgetProvider : AppWidgetProvider() {
    override fun onReceive(context: Context, intent: Intent) {
        val pending: PendingResult? = goAsync()
        inBackground {
            try {
                handle(context, intent)
            } finally {
                pending?.finish()
            }
        }
    }

    private fun handle(context: Context, intent: Intent) {
        val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
        when (intent.action) {
            PREVIOUS -> WeekWidgets(context).moveBy(id, -1)
            NEXT -> WeekWidgets(context).moveBy(id, 1)
            TODAY -> WeekWidgets(context).backToToday(id)
            // The setting of the 12 or 24-hour clock is announced like a change of time.
            REDRAW, Intent.ACTION_TIME_CHANGED, Intent.ACTION_TIMEZONE_CHANGED, Intent.ACTION_LOCALE_CHANGED,
            Intent.ACTION_MY_PACKAGE_REPLACED -> WeekWidgets(context).drawAll()
            else -> super.onReceive(context, intent)
        }
    }

    /** A new widget, or a restart of the phone, which forgot the alarm. */
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) = WeekWidgets(context).drawAll()

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) =
        WeekWidgets(context).draw(id)

    override fun onDeleted(context: Context, ids: IntArray) = WeekWidgets(context).forget(ids)

    override fun onDisabled(context: Context) = WeekWidgets(context).stop()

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
