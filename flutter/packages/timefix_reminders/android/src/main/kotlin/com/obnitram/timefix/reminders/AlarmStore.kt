package com.obnitram.timefix.reminders

import android.content.Context
import android.util.Log
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

internal const val TAG = "TimefixAlarm"

/** An alarm as planned by the Dart side, which wrote its texts. */
data class Alarm(
    val id: Int,
    val at: Long,
    val title: String,
    val body: String,
    /** Handed back to Dart when the notification is opened: "ring:{json}". */
    val payload: String,
    /** Id it takes once snoozed. */
    val snoozeId: Int,
    /** When it started to ring; 0 while it is planned. */
    val since: Long = 0,
) {
    /** The same payload, with fields of the alert it describes replaced. */
    internal fun payloadWith(prefix: String, vararg fields: Pair<String, Any>): String = try {
        val json = JSONObject(payload.substringAfter(':'))
        val alert = json.getJSONObject("a")
        for ((name, value) in fields) alert.put(name, value)
        prefix + json
    } catch (e: JSONException) {
        Log.w(TAG, "Unreadable payload of alarm $id", e)
        payload
    }

    internal fun toJson() = JSONObject()
        .put("id", id)
        .put("at", at)
        .put("title", title)
        .put("body", body)
        .put("payload", payload)
        .put("snoozeId", snoozeId)
        .put("since", since)

    internal companion object {
        fun of(json: JSONObject) = Alarm(
            id = json.getInt("id"),
            at = json.getLong("at"),
            title = json.optString("title"),
            body = json.optString("body"),
            payload = json.optString("payload"),
            snoozeId = json.getInt("snoozeId"),
            since = json.optLong("since"),
        )
    }
}

/** Behaviour and texts of the alarms, from the settings of the app. */
internal class AlarmOptions(val json: JSONObject) {
    val sound: String get() = json.optString("sound", "system")
    val vibrate: Boolean get() = json.optBoolean("vibrate", true)
    val autoStopMs: Long get() = json.optLong("autoStopMs", 5 * 60_000L)
    val snoozeMs: Long get() = json.optLong("snoozeMs", 10 * 60_000L)

    /** Whether the lock screen may show the event. */
    val showDetails: Boolean get() = json.optBoolean("showDetails", true)

    fun text(name: String): String = json.optString(name, "TimeFix")
}

/**
 * What must survive the process: Android starts it again for each alarm, and
 * forgets every alarm when the phone restarts. Only used on the main thread.
 */
internal class AlarmStore(context: Context) {
    private val prefs = context.getSharedPreferences("timefix_alarms", Context.MODE_PRIVATE)

    var options: AlarmOptions
        get() = AlarmOptions(prefs.getString("options", null)?.let(::JSONObject) ?: JSONObject())
        set(value) = write("options", value.json.toString())

    var planned: List<Alarm>
        get() = alarms("planned")
        set(value) = write("planned", value)

    /** Ringing now, the first one to ring first. */
    var ringing: List<Alarm>
        get() = alarms("ringing")
        set(value) = write("ringing", value)

    /** Alarms snoozed from their notification, unknown to Dart so far. */
    var snoozed: List<Alarm>
        get() = alarms("snoozed")
        set(value) = write("snoozed", value)

    private fun alarms(key: String): List<Alarm> = try {
        val array = JSONArray(prefs.getString(key, null) ?: "[]")
        List(array.length()) { Alarm.of(array.getJSONObject(it)) }
    } catch (e: JSONException) {
        Log.e(TAG, "Unreadable alarms ($key)", e)
        emptyList()
    }

    private fun write(key: String, alarms: List<Alarm>) =
        write(key, JSONArray(alarms.map { it.toJson() }).toString())

    /** Written at once: the process may be killed right after a receiver returns. */
    private fun write(key: String, value: String) {
        prefs.edit().putString(key, value).commit()
    }
}
