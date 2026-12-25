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
        val titles =
            if (start.month == end.month) listOf("LLLL", "LLL").map { month(start, it, hasYear) }
            else listOf(start.year != end.year, false).map { twoYears ->
                month(start, "LLL", twoYears) + " – " + month(end, "LLL", hasYear)
            }
        return titles.map(::capitalized)
    }

    /** "W", or "Wed" with 3 [letters]. */
    fun weekday(day: LocalDate, letters: Int): String =
        capitalized(format(day, if (letters == 1) "EEEEE" else "EEE").removeSuffix("."))

    /** "Wednesday 11 November". */
    fun spokenDay(day: LocalDate): String = format(day, "EEEE d MMMM")

    /** "14" or "2 PM". */
    fun hour(hour: Int): String = format(LocalTime.of(hour, 0), if (is24Hour) "H" else "h a")

    /** "10:00 – 12:00". */
    fun times(event: WeekEvent, zone: ZoneId): String = time(event.start, zone) + " – " + time(event.end, zone)

    private fun time(at: Long, zone: ZoneId) =
        format(Instant.ofEpochMilli(at).atZone(zone), if (is24Hour) "HH:mm" else "h:mm a")

    /**
     * What a screen reader says of a block: both days when it goes past
     * midnight, because nothing else tells which part of the event this is.
     */
    fun spokenBlock(event: WeekEvent, zone: ZoneId): String {
        val first = dayOf(event.start, zone)
        val last = lastDay(event, zone)
        return spoken(
            event,
            if (first == last) "${spokenDay(first)}, ${times(event, zone)}"
            else "${spokenDay(first)}, ${time(event.start, zone)} – ${spokenDay(last)}, ${time(event.end, zone)}")
    }

    /** What a screen reader says of a bar: its first and its last day, even in another week. */
    fun spokenBar(bar: DayBar, week: Week, zone: ZoneId): String {
        val first = if (bar.before) dayOf(bar.event.start, zone) else week.day(bar.first)
        val last = if (bar.after) lastDay(bar.event, zone) else week.day(bar.last)
        return spoken(bar.event, listOf(first, last).distinct().joinToString(" – ", transform = ::spokenDay))
    }

    private fun spoken(event: WeekEvent, moment: String) = listOfNotNull(
        event.title, moment, if (event.declined) get(R.string.week_widget_declined) else null,
    ).joinToString(", ")

    private fun dayOf(at: Long, zone: ZoneId) = Instant.ofEpochMilli(at).atZone(zone).toLocalDate()

    /** An event that ends at midnight is not on the next day. */
    private fun lastDay(event: WeekEvent, zone: ZoneId) = dayOf(maxOf(event.start, event.end - 1), zone)

    private fun format(time: TemporalAccessor, pattern: String) =
        DateTimeFormatter.ofPattern(pattern, locale).format(time)

    private fun capitalized(text: String) = text.replaceFirstChar { it.titlecase(locale) }
}
