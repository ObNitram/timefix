package com.obnitram.timefix.widget

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.time.LocalDate

@RunWith(RobolectricTestRunner::class)
class WeekSnapshotTest {
    @Test
    fun `reads the example of the app`() {
        assertEquals(17, example.weeks.size)
        val week = richWeek
        assertEquals(LocalDate.of(2026, 11, 9), week.start)
        assertEquals(0 to 24, week.fromHour to week.toHour)

        val trip = week.allDay.single { it.event.id == "trip" }
        assertEquals(listOf(5, 6, 0), listOf(trip.first, trip.last, trip.lane))
        assertTrue(trip.after)
        assertFalse(trip.before)

        val call = week.timed.single { it.event.id == "call" }
        assertEquals(listOf(2, 11 * 60, 12 * 60 + 30), listOf(call.day, call.from, call.to))
        assertEquals(listOf(0.5, 0.5), listOf(call.left, call.width))
        assertEquals("Appel client", call.event.title)
        assertEquals(0xFFD50000.toInt(), call.event.look.current.fill)
        assertEquals(0xFFFFFFFF.toInt(), call.event.look.current.text)
        assertEquals(0xFFE9898C.toInt(), call.event.look.pastLight.fill)
        assertEquals(0xFF690A0D.toInt(), call.event.look.pastDark.fill)
        assertEquals(listOf("training"), week.timed.filter { it.event.declined }.map { it.event.id })
    }

    @Test
    fun `a damaged snapshot is no snapshot`() {
        assertNull(WeekSnapshot.parse(""))
        assertNull(WeekSnapshot.parse("[]"))
        assertNull(WeekSnapshot.parse(exampleJson.dropLast(100)))
        val compact = JSONObject(exampleJson).toString()
        assertNotNull(WeekSnapshot.parse(compact))
        val damages = listOf(
            "\"version\":1" to "\"version\":2",
            "\"weeks\"" to "\"week\"",
            "2026-11-09" to "2026-13-09",
            "#039BE5" to "bluish",
            "\"hours\":[0,24]" to "\"hours\":[0,25]",
            "\"day\":2" to "\"day\":7",
            "\"color\":0" to "\"color\":70",
            "\"lane\":0" to "\"lane\":-1",
        )
        for ((text, damage) in damages) {
            assertTrue(text, text in compact)
            assertNull(damage, WeekSnapshot.parse(compact.replace(text, damage)))
        }
    }

    @Test
    fun `the current week starts and ends at midnight`() {
        fun startOf(day: String) = example.weekOf(LocalDate.parse(day))?.start?.toString()
        assertEquals("2026-11-02", startOf("2026-11-08"))
        assertEquals("2026-11-09", startOf("2026-11-09"))
        assertEquals("2026-11-09", startOf("2026-11-15"))
        assertEquals("2026-11-16", startOf("2026-11-16"))
        // The clocks change on Sunday 25 October.
        assertEquals("2026-10-19", startOf("2026-10-25"))
        assertEquals("2026-10-26", startOf("2026-10-26"))
        // Before and after the snapshot.
        assertNull(startOf("2026-10-11"))
        assertEquals("2027-02-01", startOf("2027-02-07"))
        assertNull(startOf("2027-02-08"))
    }
}
