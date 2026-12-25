package com.obnitram.timefix.widget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.time.LocalDate

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [26, 36])
class WidgetTapsTest {
    private val context: Context = RuntimeEnvironment.getApplication()
    private val taps = WidgetTaps(context, 7)
    private val day = LocalDate.of(2026, 11, 11)
    private val call = richWeek.timed.single { it.event.id == "call" }.event

    private fun intentOf(pending: PendingIntent): Intent = shadowOf(pending).savedIntent

    @Test
    fun `the app receives what was touched`() {
        assertEquals(mapOf("kind" to "day", "day" to "2026-11-11"), widgetRequest(intentOf(taps.openDay(day))))
        assertEquals(mapOf("kind" to "week", "day" to "2026-11-11"), widgetRequest(intentOf(taps.openWeek(day))))
        assertEquals(
            mapOf("kind" to "event", "id" to "call", "start" to call.start, "end" to call.end, "day" to "2026-11-11"),
            widgetRequest(intentOf(taps.openEvent(call, day))))
        assertEquals(Intent.ACTION_INSERT, intentOf(taps.newEvent()).action)
        assertNull(widgetRequest(intentOf(taps.openApp())))
    }

    @Test
    fun `each tap has its own intent, which opens the app without an address`() {
        val all = listOf(
            taps.openApp(), taps.newEvent(), taps.openWeek(day), taps.openDay(day), taps.openDay(day.plusDays(1)),
            taps.openEvent(call, day), taps.openEvent(call, day.plusDays(1)), WidgetTaps(context, 8).openDay(day),
        )
        for ((i, pending) in all.withIndex()) {
            assertTrue(shadowOf(pending).isActivity)
            assertTrue(shadowOf(pending).isImmutable)
            val intent = intentOf(pending)
            assertEquals("com.obnitram.timefix.MainActivity", intent.component?.className)
            assertNull(intent.data)
            for (other in all.drop(i + 1)) assertNotEquals(pending, other)
        }
        assertEquals(taps.openDay(day), taps.openDay(day))
    }

    @Test
    fun `the buttons talk to the widget`() {
        val next = taps.change(WeekWidgetProvider.NEXT)
        assertTrue(shadowOf(next).isBroadcast)
        assertEquals(7, intentOf(next).getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, 0))
        assertNotEquals(next, taps.change(WeekWidgetProvider.PREVIOUS))
        assertNotEquals(next, WidgetTaps(context, 8).change(WeekWidgetProvider.NEXT))
    }

    @Test
    fun `a request made up by another app opens nothing`() {
        val event = intentOf(taps.openEvent(call, day))
        for (wrong in listOf("", "2026-02-30", "+12026-11-11", "tomorrow")) {
            assertNull(widgetRequest(Intent(event).putExtra("day", wrong)))
        }
        assertNull(widgetRequest(Intent(event).putExtra("day", 3)))
        assertNull(widgetRequest(Intent(event).putExtra("id", "")))
        assertNull(widgetRequest(Intent(event).putExtra("id", "x".repeat(5000))))
        assertNull(widgetRequest(Intent(event.action)))
        assertNull(widgetRequest(Intent()))
    }
}
