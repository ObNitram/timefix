package com.obnitram.timefix.widget

import android.app.Application
import android.provider.Settings
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.time.LocalDate

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [26, 36])
class WeekTextsTest {
    private val application: Application = RuntimeEnvironment.getApplication()
    private val wednesday = LocalDate.of(2026, 11, 11)

    private fun texts(language: String, clock: String = "24"): WeekTexts {
        RuntimeEnvironment.setQualifiers(language)
        Settings.System.putString(application.contentResolver, Settings.System.TIME_12_24, clock)
        return WeekTexts(application)
    }

    @Test
    fun title() {
        fun titles(language: String, start: String) = texts(language).titles(LocalDate.parse(start), 2026)
        assertEquals(listOf("Novembre", "Nov."), titles("fr", "2026-11-09"))
        assertEquals("Nov. – déc.", titles("fr", "2026-11-30").first())
        assertEquals(listOf("Déc. 2026 – janv. 2027", "Déc. – janv. 2027"), titles("fr", "2026-12-28"))
        assertEquals("Janvier 2027", titles("fr", "2027-01-04").first())
        assertEquals("Mars – avr. 2027", titles("fr", "2027-03-29").first())
        assertEquals(listOf("November", "Nov"), titles("en", "2026-11-09"))
        assertEquals("Nov – Dec", titles("en", "2026-11-30").first())
        assertEquals("Dec 2026 – Jan 2027", titles("en", "2026-12-28").first())
        // English for the languages without a translation.
        assertEquals("November", titles("de", "2026-11-09").first())
    }

    @Test
    fun `days and hours`() {
        val french = texts("fr")
        assertEquals("M", french.weekday(wednesday, 1))
        assertEquals("Mer", french.weekday(wednesday, 3))
        assertEquals("14", french.hour(14))
        val english = texts("en", clock = "12")
        assertEquals("W", english.weekday(wednesday, 1))
        assertEquals("Wed", english.weekday(wednesday, 3))
        assertEquals("2 PM", english.hour(14))
        assertEquals("12 PM", english.hour(12))
    }

    @Test
    fun `what a screen reader says`() {
        val zone = inParis("2026-11-11T11:20").zone
        val workshop = richWeek.timed.single { it.event.id == "project" }.event
        val training = richWeek.timed.single { it.event.id == "training" }.event
        assertEquals(
            "Atelier produit, mercredi 11 novembre, 10:00 – 12:00",
            texts("fr").spokenEvent(workshop, wednesday, zone))
        assertEquals(
            "Atelier produit, Wednesday 11 November, 10:00 AM – 12:00 PM",
            texts("en", clock = "12").spokenEvent(workshop, wednesday, zone))
        assertEquals("Atelier produit, Wednesday 11 November", texts("en").spokenEvent(workshop, wednesday, null))
        assertEquals(
            "Formation sécurité, Thursday 12 November, 14:00 – 17:00, declined",
            texts("en").spokenEvent(training, wednesday.plusDays(1), zone))
    }
}
