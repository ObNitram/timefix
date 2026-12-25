package com.obnitram.timefix.widget

import android.graphics.Color
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.time.LocalDate

/** The weeks computed by week_snapshot.dart, which describes the format. */
internal class WeekSnapshot(val weeks: List<Week>) {
    /** Null when the snapshot does not go as far as [day]. */
    fun weekOf(day: LocalDate): Week? = weeks.find { day >= it.start && day < it.start.plusDays(7) }

    companion object {
        private const val VERSION = 1

        /** Null when [json] is damaged or was written for another version of the widget. */
        fun parse(json: String): WeekSnapshot? = try {
            val root = JSONObject(json)
            if (root.getInt("version") != VERSION) null
            else {
                val colors = root.getJSONArray("colors").objects().map(::look)
                WeekSnapshot(root.getJSONArray("weeks").objects().map { week(it, colors) })
            }
        } catch (e: JSONException) {
            null
        } catch (e: RuntimeException) {
            // A date, a color or a position that makes no sense.
            null
        }

        private fun week(json: JSONObject, colors: List<EventLook>): Week {
            val hours = json.getJSONArray("hours")
            val from = hours.getInt(0)
            val to = hours.getInt(1)
            require(from in 0 until to && to <= 24)
            return Week(
                start = LocalDate.parse(json.getString("start")),
                fromHour = from,
                toHour = to,
                allDay = json.getJSONArray("allDay").objects().map { bar(it, colors) },
                timed = json.getJSONArray("timed").objects().map { block(it, colors) },
            )
        }

        private fun bar(json: JSONObject, colors: List<EventLook>): DayBar {
            val bar = DayBar(
                event = event(json, colors),
                first = json.getInt("first"),
                last = json.getInt("last"),
                lane = json.getInt("lane"),
                before = json.optBoolean("before"),
                after = json.optBoolean("after"),
            )
            require(bar.first in 0..bar.last && bar.last < 7 && bar.lane >= 0)
            return bar
        }

        private fun block(json: JSONObject, colors: List<EventLook>): TimedBlock {
            val block = TimedBlock(
                event = event(json, colors),
                day = json.getInt("day"),
                from = json.getInt("from"),
                to = json.getInt("to"),
                left = json.getDouble("left"),
                width = json.getDouble("width"),
            )
            require(block.day in 0..6 && block.from in 0 until block.to && block.to <= 24 * 60)
            require(block.left >= 0 && block.width > 0 && block.left + block.width < 1.01)
            return block
        }

        private fun event(json: JSONObject, colors: List<EventLook>): WeekEvent {
            val color = json.getInt("color")
            require(color in colors.indices)
            return WeekEvent(
                id = json.getString("id"),
                title = json.getString("title"),
                start = json.getLong("start"),
                end = json.getLong("end"),
                look = colors[color],
                declined = json.optBoolean("declined"),
            )
        }

        private fun look(json: JSONObject) = EventLook(
            current = paint(json),
            pastLight = paint(json.getJSONObject("pastLight")),
            pastDark = paint(json.getJSONObject("pastDark")),
        )

        private fun paint(json: JSONObject) =
            EventPaint(Color.parseColor(json.getString("fill")), Color.parseColor(json.getString("text")))

        private fun JSONArray.objects(): List<JSONObject> = List(length()) { getJSONObject(it) }
    }
}

/** Seven days from [start], whose events go from [fromHour] to [toHour]. */
internal class Week(
    val start: LocalDate,
    val fromHour: Int,
    val toHour: Int,
    val allDay: List<DayBar>,
    val timed: List<TimedBlock>,
) {
    fun day(index: Int): LocalDate = start.plusDays(index.toLong())
}

/** An occurrence of an event. [start] and [end] are instants, in milliseconds. */
internal class WeekEvent(
    val id: String,
    val title: String,
    val start: Long,
    val end: Long,
    val look: EventLook,
    val declined: Boolean,
)

/** Colors of an event, then those it takes once it is over. */
internal class EventLook(val current: EventPaint, val pastLight: EventPaint, val pastDark: EventPaint)

internal class EventPaint(val fill: Int, val text: Int)

/** An event above the grid, on the days [first] to [last] and the row [lane]. */
internal class DayBar(
    val event: WeekEvent,
    val first: Int,
    val last: Int,
    val lane: Int,
    /** It started before the week, or ends after it. */
    val before: Boolean,
    val after: Boolean,
)

/** An event of the grid, from the minute [from] to the minute [to] of a [day]. */
internal class TimedBlock(
    val event: WeekEvent,
    val day: Int,
    val from: Int,
    val to: Int,
    /** Fractions of the width of the day. */
    val left: Double,
    val width: Double,
)
