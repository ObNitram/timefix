package com.obnitram.timefix.widget

import android.app.AlarmManager
import android.app.Application
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Intent
import android.os.Bundle
import android.os.Parcel
import android.util.SizeF
import android.view.View
import android.view.ViewGroup
import android.widget.TextView
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlarmManager
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [26, 31, 36])
class WeekWidgetsTest {
    private val application: Application = RuntimeEnvironment.getApplication()
    private val manager = AppWidgetManager.getInstance(application)
    private val alarms = shadowOf(application.getSystemService(AlarmManager::class.java))
    private val store = WeekWidgetStore(application)
    private val today = LocalDate.now()

    /** The permission is in the manifest of the app. */
    @Before
    fun allowExactAlarms() = ShadowAlarmManager.setCanScheduleExactAlarms(true)

    private fun addWidget(id: Int) =
        shadowOf(manager).bindAppWidgetId(id, ComponentName(application, WeekWidgetProvider::class.java))

    private fun send(action: String, id: Int = 1) {
        val intent = Intent(action)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, intArrayOf(id))
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_OPTIONS, Bundle())
        WeekWidgetProvider().onReceive(application, intent)
        val done = CountDownLatch(1)
        WeekWidgetProvider.inBackground { done.countDown() }
        assertTrue(done.await(60, TimeUnit.SECONDS))
    }

    /** Number of the first day shown by the widget [id], null for the message. */
    private fun firstDay(id: Int = 1): String? =
        shadowOf(manager).getViewFor(id).findViewById<TextView>(R.id.week_widget_number)?.text?.toString()

    private fun visibility(button: Int) = shadowOf(manager).getViewFor(1).findViewById<View>(button).visibility

    private fun dayNumber(offset: Long) = today.plusDays(offset).dayOfMonth.toString()

    @Test
    fun `asks to open the app without a snapshot of today`() {
        addWidget(1)
        send(AppWidgetManager.ACTION_APPWIDGET_UPDATE)
        assertNull(firstDay())
        val root = shadowOf(manager).getViewFor(1).findViewById<ViewGroup>(android.R.id.background)
        assertEquals("Open TimeFix to show your week", (root.getChildAt(0) as TextView).text)
        assertTrue(root.hasOnClickListeners())

        WeekWidgets(application).update(snapshotAround(today))
        assertEquals(dayNumber(-2), firstDay())

        WeekWidgets(application).update(snapshotAround(today.minusDays(30)))
        assertNull(firstDay())
        WeekWidgets(application).update("{")
        assertNull(firstDay())
    }

    @Test
    fun `the arrows change the week of one widget, up to the ends`() {
        addWidget(1)
        addWidget(2)
        WeekWidgets(application).update(snapshotAround(today))
        assertEquals(View.GONE, visibility(R.id.week_widget_today))

        send(WeekWidgetProvider.NEXT)
        assertEquals(dayNumber(5), firstDay())
        assertEquals(dayNumber(-2), firstDay(2))
        assertEquals(View.VISIBLE, visibility(R.id.week_widget_today))
        assertEquals(View.INVISIBLE, visibility(R.id.week_widget_next))
        send(WeekWidgetProvider.NEXT)
        assertEquals(dayNumber(5), firstDay())

        // An event changes: the widget stays where it is.
        WeekWidgets(application).update(snapshotAround(today).replace("8,19", "7,19"))
        assertEquals(dayNumber(5), firstDay())

        send(WeekWidgetProvider.TODAY)
        assertEquals(dayNumber(-2), firstDay())
        send(WeekWidgetProvider.PREVIOUS)
        assertEquals(dayNumber(-9), firstDay())
        assertEquals(View.INVISIBLE, visibility(R.id.week_widget_previous))
    }

    @Test
    fun `the chosen week is forgotten the next day, or with the widget`() {
        store.chooseWeek(1, today.plusDays(5), today)
        assertEquals(today.plusDays(5), store.chosenWeek(1, today))
        assertNull(store.chosenWeek(1, today.plusDays(1)))
        assertNull(store.chosenWeek(2, today))
        send(AppWidgetManager.ACTION_APPWIDGET_DELETED)
        assertNull(store.chosenWeek(1, today))
    }

    @Test
    fun `is drawn again at the next quarter of an hour, without waking the phone`() {
        send(WeekWidgetProvider.REDRAW)
        assertTrue(alarms.scheduledAlarms.isEmpty())
        for (action in listOf(
            AppWidgetManager.ACTION_APPWIDGET_UPDATE, WeekWidgetProvider.REDRAW, Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED, Intent.ACTION_LOCALE_CHANGED, Intent.ACTION_MY_PACKAGE_REPLACED,
        )) {
            addWidget(1)
            send(action)
            val alarm = alarms.scheduledAlarms.single()
            assertEquals(AlarmManager.RTC, alarm.getType())
            val at = Instant.ofEpochMilli(alarm.triggerAtMs).atZone(ZoneId.systemDefault())
            assertEquals(action, 0, at.minute % 15 + at.second)
            assertTrue(alarm.triggerAtMs - System.currentTimeMillis() in 0..15 * 60_000)
            // Exact: Android would delay another one by ten minutes.
            assertEquals(0, alarm.windowLengthMs)
            send(AppWidgetManager.ACTION_APPWIDGET_DISABLED)
            assertTrue(alarms.scheduledAlarms.isEmpty())
        }
    }

    @Test
    @Config(sdk = [31, 36])
    fun `is drawn a little later without the right to exact alarms`() {
        ShadowAlarmManager.setCanScheduleExactAlarms(false)
        addWidget(1)
        send(WeekWidgetProvider.REDRAW)
        assertEquals(60_000, alarms.scheduledAlarms.single().windowLengthMs)
    }

    @Test
    fun `an app that was stopped by force plans the next drawing again`() {
        val json = snapshotAround(today)
        val widgets = WeekWidgets(application)
        widgets.update(json)
        widgets.update(json)
        assertTrue(alarms.scheduledAlarms.isEmpty())
        addWidget(1)
        widgets.update(json)
        assertEquals(1, alarms.scheduledAlarms.size)
    }

    @Test
    fun `the same snapshot costs nothing`() {
        val json = snapshotAround(today)
        assertTrue(store.save(json))
        assertFalse(store.save(json))
        assertTrue(store.save(json.replace("8,19", "7,19")))
        assertNotNull(store.snapshot())
    }

    @Test
    fun `asks the launcher to add the widget`() {
        val widgets = WeekWidgets(application)
        assertFalse(widgets.canPin())
        shadowOf(manager).setRequestPinAppWidgetSupported(true)
        assertTrue(widgets.canPin())
        assertTrue(widgets.pin())
        assertEquals(1, manager.getAppWidgetIds(ComponentName(application, WeekWidgetProvider::class.java)).size)
    }

    @Test
    fun `takes the size given by the launcher`() {
        addWidget(1)
        WeekWidgets(application).update(snapshotAround(today))
        fun width() = shadowOf(manager).getViewFor(1).findViewById<TextView>(R.id.week_widget_size).minWidth
        val unknown = width()
        assertTrue(unknown > 0)
        manager.updateAppWidgetOptions(1, Bundle().apply {
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 250)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, 500)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 200)
            putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 400)
        })
        send(AppWidgetManager.ACTION_APPWIDGET_OPTIONS_CHANGED)
        assertNotEquals(unknown, width())
        assertEquals(WeekStyle(application).dp(250f), width())
    }

    @Test
    fun `the busiest week fits in a message to the launcher`() {
        store.save(busyWeek(today, perDay = 60))
        val snapshot = store.snapshot()!!
        val views = WeekWidgetViews(application, 1, inParis("${today}T11:20"))
        // Those of a phone that folds. Everything is visible in the biggest.
        val sizes = listOf(SizeF(380f, 800f), SizeF(800f, 380f), SizeF(700f, 800f), SizeF(800f, 700f))
        val bytes = sizes.sumOf { size ->
            val parcel = Parcel.obtain()
            views.week(snapshot, snapshot.weeks[1], size).writeToParcel(parcel, 0)
            parcel.dataSize().also { parcel.recycle() }
        }
        assertTrue("$bytes bytes", bytes < 450_000)
    }
}
