package com.obnitram.timefix.widget

import android.graphics.Rect
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** The day and the minute of this day at which a week is drawn. */
internal class Today(val index: Int, val minute: Int)

/**
 * Hours shown when the grid is [height] high, for events going from [from] to
 * [to]. An hour gets at least [minHour]: when they do not all fit, those around
 * [nowHour]. Room that is left shows more hours, down to [maxHour] for each.
 */
internal fun visibleHours(from: Int, to: Int, height: Int, minHour: Int, maxHour: Int, nowHour: Int?): IntRange {
    val room = (height / minHour).coerceIn(1, 24)
    if (to - from > room) {
        // The hour before is only a context: never at the price of the current one.
        val first = ((nowHour ?: 9) - if (room > 1) 1 else 0).coerceIn(from, to - room)
        return first..first + room
    }
    var first = from
    var last = to
    fun roomy() = height > maxHour * (last - first)
    while (roomy() && (first > 0 || last < 24)) {
        if (last < 24) last++
        if (roomy() && first > 0) first--
    }
    return first..last
}

/**
 * The bars that fit in [rows] rows, and how many of them are missing on each
 * day. The last row of a day where some are missing says so.
 */
internal fun clipBars(bars: List<DayBar>, rows: Int): Pair<List<DayBar>, IntArray> {
    fun lanesOn(day: Int) = bars.filter { day in it.first..it.last }.maxOfOrNull { it.lane + 1 } ?: 0
    val overflows = BooleanArray(7) { lanesOn(it) > rows }
    val (shown, hidden) = bars.partition { bar ->
        bar.lane < rows - 1 || bar.lane == rows - 1 && (bar.first..bar.last).none { overflows[it] }
    }
    val missing = IntArray(7) { day -> hidden.count { day in it.first..it.last } }
    return shown to missing
}

/** Something at a place of the widget. */
internal class Placed<T>(val item: T, val box: Rect)

/** Says how many events of a [day] are not shown. */
internal class Mark(val day: Int, val count: Int, val box: Rect)

/** A block and what its box can hold: [lines] lines of title, then the time. */
internal class PlacedBlock(val block: TimedBlock, val box: Rect, val lines: Int, val hasTime: Boolean)

/**
 * Where everything goes under the title of the widget, in pixels, on an area
 * of [width] by [height].
 */
internal class WeekLayout(
    week: Week,
    val width: Int,
    val height: Int,
    today: Today?,
    style: WeekStyle,
    widestHour: Int,
    timeWidth: (WeekEvent) -> Int,
) {
    private val gap = max(1, style.dp(1f))

    /** Left edge of each day, then the right edge of the last one. */
    private val edges = IntArray(8)

    val narrowDays: Boolean

    /** Weekday and number of each day. */
    val dayHeaders: List<Rect>

    /** Diameter of the disc of today, that holds its number. */
    val dayNumber: Int

    /** Everything below: where a tap opens the day. */
    val days: List<Rect>

    val bars: List<Placed<DayBar>>

    /** Bars for which there is no row left. */
    val moreBars: List<Mark>

    /** The seven cells of each hour. */
    val hours: List<Placed<Int>>
    val hourLabels: List<Placed<Int>>
    val blocks: List<PlacedBlock>

    /** Events before and after the visible hours. */
    val earlier: List<Mark>
    val later: List<Mark>

    /** Line of the current time, whose dot is centered on the left edge of the day. */
    val now: Rect?

    init {
        edges[0] = max(style.dp(22f), widestHour + style.dp(9f))
        // Same rounding as a LinearLayout, which draws the cells.
        val right = width - style.dp(7f)
        for (d in 0 until 7) edges[d + 1] = edges[d] + max(0, right - edges[d]) / (7 - d)
        val dayWidth = edges[1] - edges[0]
        narrowDays = dayWidth < style.textDp(60f)

        dayNumber = min(style.textDp(24f), dayWidth)
        val headerHeight = style.weekday.lineHeight + dayNumber + style.dp(4f)
        dayHeaders = List(7) { Rect(edges[it], 0, edges[it + 1], headerHeight) }

        // All-day events: up to 3 rows, but most of the height is for the hours.
        val rowHeight = style.event.lineHeight + style.dp(4f)
        val lanes = week.allDay.maxOfOrNull { it.lane + 1 } ?: 0
        val rows = min(lanes, (height / 5 / rowHeight).coerceIn(1, 3))
        fun row(lane: Int, first: Int, last: Int): Rect {
            val rowTop = headerHeight + lane * rowHeight
            return Rect(edges[first], rowTop, edges[last + 1] - gap, rowTop + rowHeight - gap)
        }
        val (shownBars, missing) = clipBars(week.allDay, rows)
        bars = shownBars.map { Placed(it, row(it.lane, it.first, it.last)) }
        moreBars = missing.withIndex().filter { it.value > 0 }
            .map { (day, count) -> Mark(day, count, row(rows - 1, day, day)) }

        val top = headerHeight + rows * rowHeight + style.dp(3f)
        val bottom = max(top + 1, height - style.dp(7f))
        days = List(7) { Rect(edges[it], headerHeight, edges[it + 1] - gap, bottom) }

        val maxPerDay = if (week.timed.size > MAX_BLOCKS) MAX_BLOCKS / 7 else MAX_BLOCKS

        // The marks take the place of a part of the grid, which may hide more events.
        val markHeight = style.mark.lineHeight + style.dp(1f)
        val hasRoom = bottom - top > 2 * markHeight
        var gridTop = top
        var gridBottom = bottom
        lateinit var visible: IntRange
        lateinit var above: IntArray
        lateinit var below: IntArray
        do {
            visible = visibleHours(
                week.fromHour, week.toHour, gridBottom - gridTop,
                minHour = style.textDp(MIN_HOUR), maxHour = style.dp(MAX_HOUR), nowHour = today?.let { it.minute / 60 },
            )
            above = IntArray(7) { day -> week.timed.count { it.day == day && it.to <= visible.first * 60 } }
            below = IntArray(7) { day ->
                val rest = week.timed.filter { it.day == day && it.to > visible.first * 60 }
                rest.count { it.from >= visible.last * 60 }.coerceAtLeast(rest.size - maxPerDay)
            }
            val needsTop = hasRoom && gridTop == top && above.any { it > 0 }
            val needsBottom = hasRoom && gridBottom == bottom && below.any { it > 0 }
            if (needsTop) gridTop += markHeight
            if (needsBottom) gridBottom -= markHeight
        } while (needsTop || needsBottom)
        fun marks(counts: IntArray, from: Int, to: Int) = counts.withIndex().filter { it.value > 0 && to > from }
            .map { (day, count) -> Mark(day, count, Rect(edges[day], from, edges[day + 1] - gap, to)) }
        earlier = marks(above, top, gridTop)
        later = marks(below, gridBottom, bottom)

        fun yOf(minute: Int): Int {
            val part = (minute - visible.first * 60) / ((visible.last - visible.first) * 60f)
            return gridTop + ((gridBottom - gridTop) * part.coerceIn(0f, 1f)).roundToInt()
        }
        hours = (visible.first until visible.last).map { hour ->
            Placed(hour, Rect(edges[0], yOf(hour * 60), edges[7], yOf(hour * 60 + 60)))
        }
        hourLabels = hours.filter { it.item > 0 }.map {
            val labelTop = it.box.top - style.hour.lineHeight / 2
            Placed(it.item, Rect(0, labelTop, edges[0] - style.dp(5f), labelTop + style.hour.lineHeight))
        }

        blocks = (0 until 7).flatMap { day ->
            val shown = week.timed.filter { it.day == day && it.to > visible.first * 60 && it.from < visible.last * 60 }
                .take(maxPerDay)
            val left = edges[day]
            // The gap after the last block of a line is the one between two days.
            val room = edges[day + 1] - left
            val boxes = shown.map {
                val from = yOf(it.from)
                Rect(
                    left + (it.left * room).roundToInt(), from,
                    left + ((it.left + it.width) * room).roundToInt() - gap, max(from + 1, yOf(it.to) - gap),
                )
            }
            boxes.forEach { growToOneLine(it, boxes, gridTop, gridBottom - gap, style.event.lineHeight) }
            shown.zip(boxes) { block, box ->
                val line = style.event.lineHeight
                val textWidth = box.width() - style.dp(BLOCK_PADDING_START) - style.dp(BLOCK_PADDING_END)
                val lines = when {
                    textWidth < style.textDp(8f) || box.height() < line -> 0
                    else -> max(1, (box.height() - 2 * style.dp(BLOCK_PADDING_Y)) / line)
                }
                val hasTime = lines > 1 && !narrowDays && textWidth >= timeWidth(block.event)
                PlacedBlock(block, box, if (hasTime) lines - 1 else lines, hasTime)
            }
        }

        now = today?.takeIf { it.minute >= visible.first * 60 && it.minute < visible.last * 60 }?.let {
            val radius = style.dp(NOW_DOT) / 2
            val y = yOf(it.minute)
            Rect(edges[it.index] - radius, y - radius, edges[it.index + 1] - gap, y + radius)
        }
    }

    /**
     * Makes [box] high enough for a title when the place next to it is free: a
     * colored line of half an hour says nothing.
     */
    private fun growToOneLine(box: Rect, others: List<Rect>, top: Int, bottom: Int, line: Int) {
        val neighbours = others.filter { it !== box && it.left < box.right && it.right > box.left }
        if (box.height() < line) {
            val limit = neighbours.filter { it.top >= box.bottom }.minOfOrNull { it.top - gap } ?: bottom
            box.bottom = max(box.bottom, min(limit, box.top + line))
        }
        if (box.height() < line) {
            val limit = neighbours.filter { it.bottom <= box.top }.maxOfOrNull { it.bottom + gap } ?: top
            box.top = min(box.top, max(limit, box.bottom - line))
        }
    }

    companion object {
        const val NOW_DOT = 8f
        const val BLOCK_PADDING_START = 3f
        const val BLOCK_PADDING_END = 1f
        const val BLOCK_PADDING_Y = 1.5f

        /** Height of an hour, in dp. */
        private const val MIN_HOUR = 18f
        private const val MAX_HOUR = 48f

        /**
         * A launcher gets all the sizes of the widget in a single message, which
         * Android loses when it is bigger than about 500 kB.
         */
        const val MAX_BLOCKS = 100
    }
}
