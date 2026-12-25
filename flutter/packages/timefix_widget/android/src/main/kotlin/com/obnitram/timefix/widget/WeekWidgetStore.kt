package com.obnitram.timefix.widget

import android.content.Context
import android.util.AtomicFile
import android.util.Log
import java.io.File
import java.io.IOException
import java.time.LocalDate
import java.time.format.DateTimeParseException

internal const val TAG = "TimefixWidget"

/** What the widgets show, kept while the app is closed. */
internal class WeekWidgetStore(context: Context) {
    /** Out of the backups: another phone computes its own. */
    private val file = AtomicFile(File(context.noBackupFilesDir, "week_widget.json"))
    private val prefs = context.getSharedPreferences("timefix_widget", Context.MODE_PRIVATE)

    fun snapshot(): WeekSnapshot? = read()?.let(WeekSnapshot::parse)

    /** False when [json] was already there. */
    fun save(json: String): Boolean {
        if (json == read()) return false
        val output = file.startWrite()
        try {
            output.write(json.toByteArray())
            file.finishWrite(output)
        } catch (e: IOException) {
            file.failWrite(output)
            throw e
        }
        return true
    }

    private fun read(): String? = try {
        file.readFully().toString(Charsets.UTF_8)
    } catch (e: IOException) {
        if (file.baseFile.exists()) Log.w(TAG, "Unreadable snapshot", e)
        null
    }

    /** First day of the week chosen [today] in the widget [id]: tomorrow it shows the current one again. */
    fun chosenWeek(id: Int, today: LocalDate): LocalDate? {
        val (week, day) = prefs.getString(key(id), null)?.split(' ')?.takeIf { it.size == 2 } ?: return null
        return try {
            LocalDate.parse(week).takeIf { day == today.toString() }
        } catch (e: DateTimeParseException) {
            null
        }
    }

    fun chooseWeek(id: Int, week: LocalDate, today: LocalDate) =
        prefs.edit().putString(key(id), "$week $today").apply()

    fun forgetWeek(id: Int) = prefs.edit().remove(key(id)).apply()

    private fun key(id: Int) = "week_$id"
}
