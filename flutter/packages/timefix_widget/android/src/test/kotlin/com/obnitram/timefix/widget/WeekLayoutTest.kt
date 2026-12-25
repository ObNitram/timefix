package com.obnitram.timefix.widget

import android.graphics.Rect
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import java.time.LocalDate

@RunWith(RobolectricTestRunner::class)
class WeekLayoutTest {
    private val wednesday = Today(2, 11 * 60 + 20)

    private fun layout(week: Week, width: Int, height: Int, today: Today? = null, fontScale: Float = 1f): WeekLayout {
        RuntimeEnvironment.setFontScale(fontScale)
        val style = WeekStyle(RuntimeEnvironment.getApplication())
        return WeekLayout(
            week, style.dp(width.toFloat()), style.dp(height.toFloat()), today, style,
            widestHour = style.hour.widthOf("12 AM"), timeWidth = { style.eventTime.widthOf("10:00 AM – 11:00 AM") })
    }

    @Test
    fun `visible hours`() {
        // The same examples as on iOS.
        fun check(from: Int, to: Int, height: Int, now: Int?, expected: IntRange) =
            assertEquals("$from-$to, $height, now $now", expected, visibleHours(from, to, height, 18, 48, now))
        check(8, 19, 330, null, 8..19)
        check(8, 19, 330, 22, 8..19)
        check(6, 23, 180, 14, 13..23)
        check(6, 23, 180, 7, 6..16)
        check(6, 23, 180, 23, 13..23)
        check(6, 23, 180, null, 8..18)
        check(0, 24, 432, 3, 0..24)
        check(8, 19, 900, null, 4..23)
        check(8, 19, 2000, null, 0..24)
        check(8, 19, 10, 12, 12..13)
        check(8, 19, 10, 23, 18..19)
        check(8, 19, 10, 3, 8..9)
    }

    @Test
    fun `bars that do not fit are counted on each of their days`() {
        val event = richWeek.allDay.first().event
        fun bar(first: Int, last: Int, lane: Int) = DayBar(event, first, last, lane, before = false, after = false)
        val long = bar(0, 4, 0)
        val short = bar(1, 2, 1)
        val third = bar(1, 1, 2)
        val alone = bar(5, 5, 0)

        val (all, none) = clipBars(listOf(long, short, third, alone), 3)
        assertEquals(listOf(long, short, third, alone), all)
        assertEquals(List(7) { 0 }, none.toList())
        val (two, some) = clipBars(listOf(long, short, third, alone), 2)
        assertEquals(listOf(long, alone), two)
        assertEquals(listOf(0, 2, 1, 0, 0, 0, 0), some.toList())
        val (one, most) = clipBars(listOf(long, short, third, alone), 1)
        assertEquals(listOf(alone), one)
        assertEquals(listOf(1, 3, 2, 1, 1, 0, 0), most.toList())
    }

    @Test
    fun `nothing overlaps nor leaves its day, and nothing is forgotten`() {
        val busy = WeekSnapshot.parse(busyWeek(LocalDate.of(2026, 11, 11), 60))!!.weeks.first()
        val sizes = listOf(240 to 132, 300 to 242, 380 to 372, 411 to 600, 720 to 150, 900 to 700)
        for (week in example.weeks + busy) for ((width, height) in sizes) for (fontScale in listOf(0.85f, 1f, 2f)) {
            val name = "${week.start}, $width x $height, $fontScale"
            val today = wednesday.takeIf { week.start == richWeek.start }
            check(name, week, layout(week, width, height, today, fontScale))
        }
    }

    private fun check(name: String, week: Week, layout: WeekLayout) {
        val style = WeekStyle(RuntimeEnvironment.getApplication())
        val columns = layout.dayHeaders
        val top = layout.hours.first().box.top
        val bottom = layout.hours.last().box.bottom
        assertTrue(name, columns.last().right <= layout.width && bottom <= layout.height)

        val bars = layout.bars.map { it.box } + layout.moreBars.map { it.box }
        for (box in bars) assertTrue("$name: bar $box", box.top >= columns.first().bottom && box.bottom <= top)
        checkApart(name, bars)
        for (day in 0 until 7) {
            val shownBars = layout.bars.count { day in it.item.first..it.item.last }
            val hiddenBars = layout.moreBars.filter { it.day == day }.sumOf { it.count }
            assertEquals("$name: bars of $day", week.allDay.count { day in it.first..it.last }, shownBars + hiddenBars)

            val column = columns[day]
            val blocks = layout.blocks.filter { it.block.day == day }.map { it.box }
            val marks = (layout.earlier + layout.later).filter { it.day == day }
            for (box in blocks) {
                assertTrue("$name: $box in $column", box.left >= column.left && box.right <= column.right)
                assertTrue("$name: $box in $top..$bottom", box.top >= top && box.bottom <= bottom && !box.isEmpty)
            }
            checkApart(name, blocks + marks.map { it.box })
            assertEquals(
                "$name: events of $day", week.timed.count { it.day == day }, blocks.size + marks.sumOf { it.count })
        }
        for (block in layout.blocks) {
            val lines = block.lines * style.event.lineHeight + if (block.hasTime) style.eventTime.lineHeight else 0
            assertTrue("$name: ${block.lines} lines in ${block.box}", lines <= block.box.height())
        }
    }

    private fun checkApart(name: String, boxes: List<Rect>) {
        for ((i, a) in boxes.withIndex()) for (b in boxes.drop(i + 1)) {
            assertFalse("$name: $a and $b", Rect.intersects(a, b))
        }
    }

    @Test
    fun `the current time is on the column of today`() {
        val layout = layout(richWeek, 380, 372, wednesday)
        val hour = layout.hours.single { it.item == 11 }.box
        val line = layout.now!!
        assertEquals(layout.days[2].right, line.right)
        assertEquals(hour.top + hour.height() / 3f, line.exactCenterY(), 1.5f)

        assertNull(layout(richWeek, 380, 372).now)
        // Only the hours of the day are shown in this week.
        assertNull(layout(example.weeks.last(), 380, 372, Today(2, 2 * 60)).now)
        assertNotNull(layout(example.weeks.last(), 380, 372, Today(2, 10 * 60)).now)
    }

    @Test
    fun `a short event has a title when the place next to it is free`() {
        val blocks = layout(richWeek, 380, 372, wednesday).blocks
        fun lines(id: String, day: Int) = blocks.single { it.block.event.id == id && it.block.day == day }.lines
        assertEquals(1, lines("standup", 1))
        // Another one starts right after it.
        assertEquals(0, lines("standup", 3))
        assertEquals(1, lines("blank", 3))
    }
}
