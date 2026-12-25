package com.obnitram.timefix.widget

import android.content.Context
import android.content.res.Configuration
import android.graphics.Rect
import android.os.Build
import android.text.SpannableString
import android.text.Spanned
import android.text.style.StrikethroughSpan
import android.util.SizeF
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import java.time.LocalDate
import java.time.ZonedDateTime
import java.time.temporal.ChronoUnit
import kotlin.math.min

/**
 * Draws the widget [widgetId] as it is at [now]. Made of real views: the
 * launcher draws them again when the phone goes dark, and each event can be
 * touched and read out.
 */
internal class WeekWidgetViews(private val context: Context, widgetId: Int, private val now: ZonedDateTime) {
    private val texts = WeekTexts(context)
    private val taps = WidgetTaps(context, widgetId)
    private val style = WeekStyle(context)
    private val today = now.toLocalDate()

    fun message() = views(R.layout.week_widget_message).apply {
        setOnClickPendingIntent(android.R.id.background, taps.openApp())
    }

    /** [week], one of those of [snapshot], for a widget of that [size] in dp. */
    fun week(snapshot: WeekSnapshot, week: Week, size: SizeF): RemoteViews {
        val width = style.dp(size.width)
        val header = context.resources.getDimensionPixelSize(R.dimen.week_widget_header)
        val layout = WeekLayout(
            week, width, style.dp(size.height) - header,
            today = indexOfToday(week)?.let { Today(it, now.hour * 60 + now.minute) },
            style = style,
            widestHour = (0 until 24).maxOf { style.hour.widthOf(texts.hour(it)) },
            timeWidth = { style.eventTime.widthOf(texts.times(it, now.zone)) },
        )
        return views(R.layout.week_widget).apply {
            header(snapshot, week, size)
            setInt(R.id.week_widget_size, "setWidth", layout.width)
            setInt(R.id.week_widget_size, "setHeight", layout.height)
            // The launcher may apply the update to the views it already has.
            removeAllViews(R.id.week_widget_week)
            grid(week, layout)
        }
    }

    private fun RemoteViews.header(snapshot: WeekSnapshot, week: Week, size: SizeF) {
        val isCurrent = snapshot.weekOf(today) === week
        // Touch areas of 48 dp do not leave any room for the title of a small widget.
        val padding = style.dp(if (size.width >= 320) 10f else if (size.width >= 260) 6f else 4f)
        fun button(id: Int, visibility: Int, action: String) {
            setViewPadding(id, padding, 0, padding, 0)
            setViewVisibility(id, visibility)
            setOnClickPendingIntent(id, taps.change(action))
        }
        button(R.id.week_widget_previous,
            if (week === snapshot.weeks.first()) View.INVISIBLE else View.VISIBLE, WeekWidgetProvider.PREVIOUS)
        button(R.id.week_widget_today, if (isCurrent) View.GONE else View.VISIBLE, WeekWidgetProvider.TODAY)
        button(R.id.week_widget_next,
            if (week === snapshot.weeks.last()) View.INVISIBLE else View.VISIBLE, WeekWidgetProvider.NEXT)
        setViewPadding(R.id.week_widget_new_event, padding, 0, padding, 0)
        setOnClickPendingIntent(R.id.week_widget_new_event, taps.newEvent())

        val buttons = (if (isCurrent) 3 else 4) * (style.dp(24f) + 2 * padding)
        val room = style.dp(size.width) - buttons - style.dp(4f) -
            context.resources.getDimensionPixelSize(R.dimen.week_widget_header_start) -
            context.resources.getDimensionPixelSize(R.dimen.week_widget_header_end)
        val titles = texts.titles(week.start, today.year)
        val title = titles.find { style.title.widthOf(it) <= room } ?: titles.last()
        setTextViewText(R.id.week_widget_title, title)
        setTextViewTextSize(
            R.id.week_widget_title, TypedValue.COMPLEX_UNIT_PX, style.title.sizeFor(title, room, smallest = 12f))
        setOnClickPendingIntent(R.id.week_widget_title, taps.openWeek(week.start))
    }

    private fun RemoteViews.grid(week: Week, layout: WeekLayout) {
        fun place(view: RemoteViews, box: Rect) {
            view.setViewPadding(
                R.id.week_widget_place, box.left, box.top, layout.width - box.right, layout.height - box.bottom)
            addView(R.id.week_widget_week, view)
        }
        fun placeMarks(marks: List<Mark>, sign: Char, spoken: Int) {
            for (it in marks) place(mark(week.day(it.day), "$sign${it.count}", spoken, it.count), it.box)
        }
        val todayIndex = indexOfToday(week)

        for ((index, box) in layout.dayHeaders.withIndex()) {
            place(dayHeader(week.day(index), index == todayIndex, layout), box)
        }
        for (hour in layout.hours) {
            val row = views(R.layout.week_widget_hour)
            if (todayIndex != null) {
                row.setInt(CELLS[todayIndex], "setBackgroundResource", R.drawable.week_widget_cell_today)
            }
            place(row, hour.box)
        }
        for (label in layout.hourLabels) {
            val text = views(R.layout.week_widget_hour_label)
            text.text(R.id.week_widget_text, texts.hour(label.item), style.hour)
            place(text, label.box)
        }
        for ((index, box) in layout.days.withIndex()) {
            val day = views(R.layout.week_widget_day)
            day.setOnClickPendingIntent(R.id.week_widget_item, taps.openDay(week.day(index)))
            place(day, box)
        }
        for (bar in layout.bars) place(bar(bar.item, week.day(bar.item.first), bar.box), bar.box)
        placeMarks(layout.moreBars, '+', R.plurals.week_widget_more)
        placeMarks(layout.earlier, '↑', R.plurals.week_widget_earlier)
        for (block in layout.blocks) place(block(block, week.day(block.block.day)), block.box)
        placeMarks(layout.later, '↓', R.plurals.week_widget_later)
        if (layout.now != null) place(views(R.layout.week_widget_now), layout.now)
    }

    private fun indexOfToday(week: Week): Int? =
        ChronoUnit.DAYS.between(week.start, today).takeIf { it in 0..6 }?.toInt()

    private fun dayHeader(day: LocalDate, isToday: Boolean, layout: WeekLayout): RemoteViews {
        val header = if (isToday) R.layout.week_widget_today_header else R.layout.week_widget_day_header
        val spoken = texts.spokenDay(day)
        return views(header).apply {
            text(R.id.week_widget_weekday, texts.weekday(day, if (layout.narrowDays) 1 else 3), style.weekday)
            text(R.id.week_widget_number, "${day.dayOfMonth}", style.dayNumber)
            setInt(R.id.week_widget_number, "setWidth", layout.dayNumber)
            setInt(R.id.week_widget_number, "setHeight", layout.dayNumber)
            setContentDescription(
                R.id.week_widget_item, if (isToday) texts.get(R.string.week_widget_today_is, spoken) else spoken)
            setOnClickPendingIntent(R.id.week_widget_item, taps.openDay(day))
        }
    }

    private fun mark(day: LocalDate, text: String, spoken: Int, count: Int) = views(R.layout.week_widget_mark).apply {
        text(R.id.week_widget_text, text, style.mark)
        setContentDescription(R.id.week_widget_text, "${texts.count(spoken, count)}, ${texts.spokenDay(day)}")
        setOnClickPendingIntent(R.id.week_widget_text, taps.openDay(day))
    }

    private fun bar(bar: DayBar, day: LocalDate, box: Rect) = views(R.layout.week_widget_block).apply {
        event(bar.event, day)
        // See week_widget_block.xml.
        val squareSides = (if (bar.before) 1 else 0) + (if (bar.after) 2 else 0)
        if (squareSides > 0) setInt(R.id.week_widget_item, "setImageLevel", squareSides)
        setContentDescription(R.id.week_widget_item, texts.spokenEvent(bar.event, day, zone = null))
        title(bar.event, lines = 1, box)
    }

    private fun block(placed: PlacedBlock, day: LocalDate): RemoteViews {
        val event = placed.block.event
        val layout = if (placed.hasTime) R.layout.week_widget_block_with_time else R.layout.week_widget_block
        return views(layout).apply {
            event(event, day)
            setContentDescription(R.id.week_widget_item, texts.spokenEvent(event, day, now.zone))
            if (placed.lines == 0) setViewVisibility(R.id.week_widget_text, View.GONE)
            else title(event, placed.lines, placed.box)
            if (placed.hasTime) {
                text(R.id.week_widget_time, texts.times(event, now.zone), style.eventTime)
                textColor(R.id.week_widget_time, event)
                setViewPadding(R.id.week_widget_time, style.dp(WeekLayout.BLOCK_PADDING_START), 0, 0, 0)
            }
        }
    }

    private fun RemoteViews.event(event: WeekEvent, day: LocalDate) {
        if (event.declined) {
            setInt(R.id.week_widget_item, "setBackgroundResource", R.drawable.week_widget_declined)
            setImageViewResource(R.id.week_widget_item, R.drawable.week_widget_outline)
        }
        color(R.id.week_widget_item, "setColorFilter", event) { it.fill }
        setOnClickPendingIntent(R.id.week_widget_item, taps.openEvent(event, day))
    }

    /** The title of [event] on whole lines: what does not fit in [box] is left out. */
    private fun RemoteViews.title(event: WeekEvent, lines: Int, box: Rect) {
        val start = style.dp(WeekLayout.BLOCK_PADDING_START)
        val end = style.dp(WeekLayout.BLOCK_PADDING_END)
        val top = style.dp(WeekLayout.BLOCK_PADDING_Y).let {
            if (lines == 1) min(it, (box.height() - style.event.lineHeight) / 2) else it
        }
        val title = style.event.startOf(event.title, lines * (box.width() - start - end))
        text(R.id.week_widget_text, if (event.declined) struckThrough(title) else title, style.event)
        textColor(R.id.week_widget_text, event)
        setViewPadding(R.id.week_widget_text, start, top, end, 0)
        if (lines == 1) setBoolean(R.id.week_widget_text, "setSingleLine", true)
        else setInt(R.id.week_widget_text, "setMaxLines", lines)
    }

    private fun RemoteViews.textColor(id: Int, event: WeekEvent) {
        if (!event.declined) color(id, "setTextColor", event) { it.text }
        else if (Build.VERSION.SDK_INT >= 31) setColor(id, "setTextColor", R.color.week_widget_text)
        else setTextColor(id, context.getColor(R.color.week_widget_text))
    }

    /** One of the colors of [event], for the light and the dark mode. */
    private fun RemoteViews.color(id: Int, method: String, event: WeekEvent, pick: (EventPaint) -> Int) {
        val isOver = event.end <= now.toInstant().toEpochMilli()
        val light = pick(if (isOver) event.look.pastLight else event.look.current)
        val dark = pick(if (isOver) event.look.pastDark else event.look.current)
        if (Build.VERSION.SDK_INT >= 31) return setColorInt(id, method, light, dark)
        // An older launcher only follows the mode at the next update.
        val mode = context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK
        setInt(id, method, if (mode == Configuration.UI_MODE_NIGHT_YES) dark else light)
    }

    private fun RemoteViews.text(id: Int, text: CharSequence, font: WeekStyle.Font) {
        setTextViewText(id, text)
        setTextViewTextSize(id, TypedValue.COMPLEX_UNIT_PX, font.size)
    }

    private fun struckThrough(text: String) =
        SpannableString(text).apply { setSpan(StrikethroughSpan(), 0, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE) }

    private fun views(layout: Int) = RemoteViews(context.packageName, layout)

    private companion object {
        val CELLS = intArrayOf(
            R.id.week_widget_cell_0, R.id.week_widget_cell_1, R.id.week_widget_cell_2, R.id.week_widget_cell_3,
            R.id.week_widget_cell_4, R.id.week_widget_cell_5, R.id.week_widget_cell_6,
        )
    }
}
