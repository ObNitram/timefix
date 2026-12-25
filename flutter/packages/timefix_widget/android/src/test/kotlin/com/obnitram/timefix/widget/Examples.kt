package com.obnitram.timefix.widget

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZonedDateTime
import java.util.TimeZone

/** The example computed by week_snapshot.dart: "today" is Wednesday 11 November 2026, in Paris. */
internal val exampleJson = File("../../../test/fixtures/week_widget.json").readText()
internal val example get() = WeekSnapshot.parse(exampleJson)!!

/** The richest week of the example. */
internal val richWeek get() = example.weekOf(LocalDate.of(2026, 11, 11))!!

/** The moment [time], for example "2026-11-11T11:20", for a phone that is in Paris. */
internal fun inParis(time: String): ZonedDateTime {
    val zone = ZoneId.of("Europe/Paris")
    TimeZone.setDefault(TimeZone.getTimeZone(zone))
    return LocalDateTime.parse(time).atZone(zone)
}

/** Three weeks, without events unless [timed] or [allDay] are given. The second one holds [today]. */
internal fun snapshotAround(
    today: LocalDate, timed: List<Map<String, Any>> = emptyList(), allDay: List<Map<String, Any>> = emptyList(),
): String {
    val paint = mapOf("fill" to "#039BE5", "text" to "#1F1F1F")
    val weeks = (-1L..1L).map { index ->
        mapOf(
            "start" to today.plusDays(7 * index - 2).toString(),
            "hours" to listOf(8, 19), "allDay" to allDay, "timed" to timed,
        )
    }
    return JSONObject()
        .put("version", 1)
        .put("weeks", JSONArray(weeks.map(::JSONObject)))
        .put("colors", JSONArray(listOf(JSONObject(paint + mapOf("pastLight" to paint, "pastDark" to paint)))))
        .toString()
}

/** An event of a snapshot, with the [place] of its bar or its block. */
internal fun event(id: String, title: String, vararg place: Pair<String, Any>): Map<String, Any> =
    mapOf("id" to id, "title" to title, "start" to 1794384000000, "end" to 1794384900000, "color" to 0, *place)

/** A week with [perDay] short events every day, and three rows of bars. */
internal fun busyWeek(today: LocalDate, perDay: Int): String {
    val title = "Réunion d'équipe ".repeat(8).take(120)
    return snapshotAround(
        today,
        timed = (0 until 7).flatMap { day ->
            (0 until perDay).map { i ->
                event(
                    "$day-$i", title,
                    "day" to day, "from" to i * 20, "to" to i * 20 + 30, "left" to i % 2 / 2.0, "width" to 0.5)
            }
        },
        allDay = (0 until 21).map { event("bar-$it", title, "first" to it % 7, "last" to it % 7, "lane" to it / 7) },
    )
}

/** The richest week of the example during the day, in the [language] of the phone. */
internal fun previewJson(language: String): String {
    val json = JSONObject(exampleJson)
    val weeks = json.getJSONArray("weeks")
    val week = (0 until weeks.length()).map(weeks::getJSONObject).single { it.getString("start") == "2026-11-09" }
    week.put("hours", JSONArray(listOf(8, 19)))
    for (list in listOf("allDay", "timed")) {
        val events = week.getJSONArray(list)
        val kept = (0 until events.length()).map(events::getJSONObject)
            .filter { it.getString("id") !in listOf("party", "blank") }
        if (language == "en") for (event in kept) event.put("title", ENGLISH.getValue(event.getString("id")))
        week.put(list, JSONArray(kept))
    }
    return json.toString()
}

private val ENGLISH = mapOf(
    "holiday" to "Holiday", "fair" to "Trade fair", "birthday" to "Zoé's birthday", "trip" to "Trip to Rome",
    "standup" to "Stand-up", "review" to "Code review", "dentist" to "Dentist", "project" to "Workshop",
    "call" to "Client call", "lunch" to "Lunch with Paul", "training" to "Safety training", "run" to "Running",
)
