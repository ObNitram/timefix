package com.obnitram.timefix.widget

import android.content.Context
import android.text.format.DateFormat
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.temporal.TemporalAccessor
import java.util.Locale

/** The texts of the widget, in the language of its resources. */
internal class WeekTexts(private val context: Context) {
    private val locale = Locale.forLanguageTag(context.getString(R.string.week_widget_locale))
    private val is24Hour = DateFormat.is24HourFormat(context)

    fun get(id: Int, vararg values: Any): String = context.getString(id, *values)

    fun count(id: Int, count: Int): String = context.resources.getQuantityString(id, count, count)

    /**
     * "November", "Nov – Dec": the months of the week, with their year when the
     * week is not entirely in the [current] one. Then the same, shorter, for a
     * narrow widget.
     */
    fun titles(start: LocalDate, current: Int): List<String> {
        val end = start.plusDays(6)
        val hasYear = start.year != current || end.year != current
        fun month(day: LocalDate, name: String, year: Boolean) = format(day, if (year) "$name yyyy" else name)
        val short =
            if (start.month == end.month) month(start, "LLL", hasYear)
            else month(start, "LLL", hasYear && start.year != end.year) + " – " + month(end, "LLL", hasYear)
        val full = if (start.month == end.month) month(start, "LLLL", hasYear) else short
        return listOf(full, short).map(::capitalized)
    }

    /** "W", or "Wed" with 3 [letters]. */
    fun weekday(day: LocalDate, letters: Int): String =
        capitalized(format(day, if (letters == 1) "EEEEE" else "EEE").removeSuffix("."))

    /** "Wednesday 11 November". */
    fun spokenDay(day: LocalDate): String = format(day, "EEEE d MMMM")

    /** "14" or "2 PM". */
    fun hour(hour: Int): String = format(LocalTime.of(hour, 0), if (is24Hour) "H" else "h a")

    /** "10:00 – 12:00". */
    fun times(event: WeekEvent, zone: ZoneId): String = listOf(event.start, event.end).joinToString(" – ") {
        format(Instant.ofEpochMilli(it).atZone(zone), if (is24Hour) "HH:mm" else "h:mm a")
    }

    /** What a screen reader says of an event shown on [day]. */
    fun spokenEvent(event: WeekEvent, day: LocalDate, zone: ZoneId?): String = listOfNotNull(
        event.title,
        spokenDay(day),
        zone?.let { times(event, it) },
        if (event.declined) get(R.string.week_widget_declined) else null,
    ).joinToString(", ")

    private fun format(time: TemporalAccessor, pattern: String) =
        DateTimeFormatter.ofPattern(pattern, locale).format(time)

    private fun capitalized(text: String) = text.replaceFirstChar { it.titlecase(locale) }
}
