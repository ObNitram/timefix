package com.obnitram.timefix.widget

import android.app.Application
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Rect
import android.provider.Settings
import android.util.SizeF
import android.view.View
import android.view.ViewGroup
import android.widget.ImageView
import android.widget.TextView
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.time.LocalDate

/** Draws the widget as a launcher does, to check it here and to look at it. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [26, 31, 36])
class RenderingTest {
    private val application: Application = RuntimeEnvironment.getApplication()
    private val snapshot = example

    @Test
    fun phone() = render("phone", SizeF(380f, 420f))

    @Test
    fun `phone, dark`() = render("phone-dark", SizeF(380f, 420f), night = true)

    @Test
    fun `phone, big text`() = render("phone-big-text", SizeF(380f, 420f), language = "en", fontScale = 1.3f)

    @Test
    fun `phone, another year`() = render("phone-next-year", SizeF(380f, 420f), week = "2026-12-28")

    @Test
    fun `phone on its side`() = render("phone-landscape", SizeF(640f, 200f), language = "en")

    @Test
    fun `phone written from right to left`() = render("phone-rtl", SizeF(380f, 420f), language = "ar")

    @Test
    fun `four by three cells`() = render("medium", SizeF(300f, 290f), language = "en", week = "2026-11-30")

    @Test
    fun small() = render("small", SizeF(240f, 180f))

    @Test
    fun tablet() = render("tablet", SizeF(760f, 640f), density = 320)

    @Test
    fun `message without data`() {
        usePhone("fr")
        val size = SizeF(380f, 420f)
        picture(show(WeekWidgetViews(application, 1, inParis(NOW)).message(), size), "message")
    }

    @Test
    fun `message without data, small with the biggest text`() {
        usePhone("fr", fontScale = 2f)
        val size = SizeF(240f, 180f)
        val host = show(WeekWidgetViews(application, 1, inParis(NOW)).message(), size)
        picture(host, "message-small")
        val text = host.all().filterIsInstance<TextView>().single()
        assertTrue(text.layout.height <= text.height - text.paddingTop - text.paddingBottom)
    }

    @Test
    fun `the title is whole in the smallest widget, even around the new year`() {
        for (language in listOf("fr", "en")) for (now in listOf(NOW, "2026-12-30T11:20", "2027-01-02T11:20")) {
            usePhone(language, fontScale = 1.3f)
            val views = WeekWidgetViews(application, 1, inParis(now))
            val size = SizeF(240f, 180f)
            for (week in snapshot.weeks) {
                val title = show(views.week(snapshot, week, size), size).findViewById<TextView>(R.id.week_widget_title)
                assertEquals("${title.text}", 0, title.layout.getEllipsisCount(0))
            }
        }
    }

    /** The phone goes dark: before Android 12, the launcher only has the colors of the resources. */
    @Test
    fun `a declined event stays readable when the phone goes dark`() {
        usePhone("fr")
        val size = SizeF(380f, 420f)
        val views = WeekWidgetViews(application, 1, inParis(NOW)).week(snapshot, richWeek, size)
        usePhone("fr", night = true)
        val title = show(views, size).all().filterIsInstance<TextView>().single { it.text.startsWith("Formation") }
        assertTrue(Color.luminance(title.currentTextColor) > 0.5)
    }

    /** The images of the list of widgets, "week_widget_preview", are the ones of Android 8. */
    @Test
    @Config(sdk = [26])
    fun `preview for the list of widgets`() {
        for (language in listOf("en", "fr")) for (night in listOf(false, true)) {
            usePhone(language, night, density = 320)
            Settings.System.putString(application.contentResolver, Settings.System.TIME_12_24, "24")
            val snapshot = WeekSnapshot.parse(previewJson(language))!!
            val views = WeekWidgetViews(application, 1, inParis(NOW))
            val size = SizeF(380f, 400f)
            val week = snapshot.weekOf(LocalDate.of(2026, 11, 11))!!
            val name = "preview-$language${if (night) "-night" else ""}"
            picture(show(views.week(snapshot, week, size), size), name, margin = 0)
        }
    }

    private fun usePhone(language: String, night: Boolean = false, fontScale: Float = 1f, density: Int = 420) {
        val direction = if (language == "ar") "ldrtl" else "ldltr"
        RuntimeEnvironment.setQualifiers(
            "$language-$direction-w411dp-h891dp-${if (night) "night" else "notnight"}-${density}dpi")
        RuntimeEnvironment.setFontScale(fontScale)
        val clock = if (language == "en") "12" else "24"
        Settings.System.putString(application.contentResolver, Settings.System.TIME_12_24, clock)
    }

    private fun render(
        name: String, size: SizeF, week: String = "2026-11-09", language: String = "fr",
        night: Boolean = false, fontScale: Float = 1f, density: Int = 420,
    ) {
        usePhone(language, night, fontScale, density)
        val views = WeekWidgetViews(application, 1, inParis(NOW))
        val shown = snapshot.weekOf(LocalDate.parse(week))!!
        val host = show(views.week(snapshot, shown, size), size) as ViewGroup
        picture(host, name)
        check(host, shown, night)
    }

    /** What a picture would only tell to somebody who looks at it. */
    private fun check(host: ViewGroup, week: Week, night: Boolean) {
        val all = host.all()
        val area = Rect(0, 0, host.width, host.height)
        val grid = host.boxOf(host.findViewById(R.id.week_widget_week))
        assertEquals(host.width, grid.right)
        assertEquals(host.height, grid.bottom)

        val headers = all.filter { it.id == R.id.week_widget_item && it is ViewGroup && it.contentDescription != null }
        assertEquals(7, headers.size)
        val columns = headers.map(host::boxOf)
        assertTrue(columns.zipWithNext().all { (a, b) -> a.right == b.left } && area.contains(columns.last()))

        // The cells, drawn by a LinearLayout, are exactly under the headers.
        val cells = listOf(R.id.week_widget_cell_0, R.id.week_widget_cell_6)
            .map { id -> host.boxOf(host.findViewById(id)) }
        assertEquals(columns.first().left, cells.first().left)
        assertEquals(columns.last().left, cells.last().left)

        val events = all.filterIsInstance<ImageView>().filter { it.id == R.id.week_widget_item }
        assertTrue(events.isNotEmpty())
        for (event in events) {
            val box = host.boxOf(event)
            assertTrue("$box", area.contains(box) && box.top >= columns.first().bottom)
            assertTrue(event.hasOnClickListeners())
            assertTrue(event.contentDescription.isNotEmpty())
        }

        // Entire lines, inside of what they describe.
        for (text in all.filterIsInstance<TextView>().filter { it.isShown && it.text.isNotEmpty() }) {
            val box = host.boxOf(text)
            assertTrue("${text.text} at $box", area.contains(box))
            val bottom = text.layout.getLineBottom(minOf(text.lineCount, text.maxLines) - 1)
            assertTrue("${text.text}: $bottom in ${text.height}", bottom <= text.height)
            assertTrue("${text.text} is out of its view", text.layout.getLineLeft(0) in 0f..text.width.toFloat())
        }
        val title = host.findViewById<TextView>(R.id.week_widget_title)
        assertEquals("${title.text} is cut", 0, title.layout.getEllipsisCount(0))

        assertEquals(night, Color.luminance(colorOf(host, host.width / 2, 4)) < 0.5)
        val holiday = events.find { it.contentDescription.startsWith("Armistice") } ?: return
        assertEquals(Color.parseColor("#F6BF26"), colorOf(holiday, holiday.width / 2, holiday.height / 2))
        // It is over: paler in the light mode, darker in the other one.
        val dentist = events.first { it.contentDescription.startsWith("Dentiste") }
        val expected = if (night) "#78601E" else "#F8DF9D"
        assertEquals(Color.parseColor(expected), colorOf(dentist, dentist.width / 2, dentist.height / 2))
    }

    private fun colorOf(view: View, x: Int, y: Int): Int {
        val picture = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        view.draw(Canvas(picture))
        return picture.getPixel(x, y)
    }

    private companion object {
        const val NOW = "2026-11-11T11:20"
    }
}
