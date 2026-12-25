package com.obnitram.timefix.widget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.util.Log
import java.time.LocalDate
import java.time.format.DateTimeParseException

private const val OPEN_DAY = "com.obnitram.timefix.widget.OPEN_DAY"
private const val OPEN_WEEK = "com.obnitram.timefix.widget.OPEN_WEEK"
private const val OPEN_EVENT = "com.obnitram.timefix.widget.OPEN_EVENT"
private const val EXTRA_DAY = "day"
private const val EXTRA_ID = "id"
private const val EXTRA_START = "start"
private const val EXTRA_END = "end"

/** What the parts of the widget [widgetId] do when they are touched. */
internal class WidgetTaps(private val context: Context, private val widgetId: Int) {
    private val opening = HashMap<List<Any>, PendingIntent>()

    fun openApp() = open(Intent.ACTION_MAIN)

    fun openDay(day: LocalDate) = open(OPEN_DAY, EXTRA_DAY to day.toString())

    fun openWeek(firstDay: LocalDate) = open(OPEN_WEEK, EXTRA_DAY to firstDay.toString())

    fun openEvent(event: WeekEvent, day: LocalDate) = open(
        OPEN_EVENT,
        EXTRA_ID to event.id, EXTRA_START to event.start, EXTRA_END to event.end, EXTRA_DAY to day.toString(),
    )

    fun newEvent() = open(Intent.ACTION_INSERT)

    /** One of the actions of [WeekWidgetProvider]. */
    fun change(action: String): PendingIntent {
        val intent = Intent(context, WeekWidgetProvider::class.java)
            .setAction(action)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, widgetId)
            .addFlags(Intent.FLAG_RECEIVER_FOREGROUND)
        return PendingIntent.getBroadcast(context, widgetId, intent, FLAGS)
    }

    /**
     * Opens the app. The request is not in the data of the intent, which
     * Flutter would take for the address of a page.
     */
    private fun open(action: String, vararg extras: Pair<String, Any>): PendingIntent =
        opening.getOrPut(listOf(action, *extras)) {
            val intent = Intent(action).setClassName(context, "com.obnitram.timefix.MainActivity").addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            for ((name, value) in extras) {
                if (value is Long) intent.putExtra(name, value) else intent.putExtra(name, "$value")
            }
            // For Android, two intents that only differ by their extras are the same.
            PendingIntent.getActivity(context, widgetId * MAX_REQUESTS + opening.size, intent, FLAGS)
        }

    private companion object {
        const val FLAGS = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        const val MAX_REQUESTS = 1000
    }
}

/**
 * What a tap on the widget asks of the app, for launch_intents.dart. Null when
 * [intent] does not come from the widget, or could not: any app may send one.
 */
fun widgetRequest(intent: Intent): Map<String, Any>? = try {
    when (intent.action) {
        OPEN_DAY -> dayOf(intent)?.let { mapOf("kind" to "day", "day" to it) }
        OPEN_WEEK -> dayOf(intent)?.let { mapOf("kind" to "week", "day" to it) }
        OPEN_EVENT -> {
            val day = dayOf(intent)
            val id = intent.getStringExtra(EXTRA_ID)
            if (day == null || id.isNullOrEmpty() || id.length > MAX_ID) null
            else mapOf(
                "kind" to "event",
                "id" to id,
                "start" to intent.getLongExtra(EXTRA_START, 0),
                "end" to intent.getLongExtra(EXTRA_END, 0),
                "day" to day,
            )
        }
        else -> null
    }
} catch (e: RuntimeException) {
    // Extras of a class this app does not have.
    Log.w(TAG, "Unreadable request", e)
    null
}

private const val MAX_ID = 2000

private fun dayOf(intent: Intent): String? = try {
    // Ten characters: the years of more than four digits are not for Dart.
    LocalDate.parse(intent.getStringExtra(EXTRA_DAY).orEmpty()).toString().takeIf { it.length == 10 }
} catch (e: DateTimeParseException) {
    null
}
