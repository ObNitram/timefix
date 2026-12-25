package com.obnitram.timefix

import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.provider.CalendarContract.EXTRA_EVENT_ALL_DAY
import android.provider.CalendarContract.EXTRA_EVENT_BEGIN_TIME
import android.provider.CalendarContract.EXTRA_EVENT_END_TIME
import android.provider.CalendarContract.Events
import android.util.Log
import com.obnitram.timefix.widget.widgetRequest
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import kotlin.concurrent.thread

/**
 * Hands new events proposed by other apps, .ics files, the launcher's shortcut
 * (see [NewEventActivity]) and the taps on the home-screen widget to
 * launch_intents.dart, which checks and reads them.
 */
class LaunchRequests(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "timefix/launch")

    /** Intent waiting for Dart to be ready. */
    private var pending: Intent? = activity.intent
    private var ready = false

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method != "ready") return@setMethodCallHandler result.notImplemented()
            ready = true
            val first = pending
            pending = null
            read(first) { result.success(it) }
        }
    }

    fun onIntent(intent: Intent) {
        if (!ready) {
            pending = intent
            return
        }
        read(intent) { if (it != null) channel.invokeMethod("open", it) }
    }

    /** Calls [then] on the main thread, with null when [intent] asks for nothing. */
    private fun read(intent: Intent?, then: (Map<String, Any?>?) -> Unit) {
        when (intent?.action) {
            Intent.ACTION_INSERT, Intent.ACTION_EDIT -> then(fields(intent))
            Intent.ACTION_VIEW -> {
                val file = intent.data
                if (file == null) return then(null)
                thread(name = "ics") {
                    val text = readText(file)
                    activity.runOnUiThread { then(mapOf("kind" to "ics", "text" to text)) }
                }
            }
            else -> then(intent?.let(::widgetRequest))
        }
    }

    private fun fields(intent: Intent): Map<String, Any?> = try {
        fun text(name: String) = intent.getCharSequenceExtra(name)?.toString()
        fun time(name: String) = if (intent.hasExtra(name)) intent.getLongExtra(name, 0) else null
        mapOf(
            "kind" to "insert",
            "title" to text(Events.TITLE),
            "eventLocation" to text(Events.EVENT_LOCATION),
            "description" to text(Events.DESCRIPTION),
            "rrule" to text(Events.RRULE),
            "allDay" to intent.getBooleanExtra(EXTRA_EVENT_ALL_DAY, false),
            "beginTime" to time(EXTRA_EVENT_BEGIN_TIME),
            "endTime" to time(EXTRA_EVENT_END_TIME),
        )
    } catch (e: RuntimeException) {
        // Extras of a class this app does not have.
        Log.w(TAG, "Unreadable event", e)
        mapOf("kind" to "insert")
    }

    /** Null when [file] cannot be read or is too big for a few events. */
    private fun readText(file: Uri): String? {
        // Not "file:": another app could name a private file of this one.
        if (file.scheme != ContentResolver.SCHEME_CONTENT) return null
        return try {
            activity.contentResolver.openInputStream(file)?.use { input ->
                val content = ByteArrayOutputStream()
                val buffer = ByteArray(16 * 1024)
                while (content.size() <= MAX_BYTES) {
                    val read = input.read(buffer)
                    if (read < 0) return@use content.toString(Charsets.UTF_8.name())
                    content.write(buffer, 0, read)
                }
                null
            }
        } catch (e: Exception) {
            Log.w(TAG, "Unreadable file", e)
            null
        }
    }

    private companion object {
        const val TAG = "TimefixLaunch"
        const val MAX_BYTES = 1024 * 1024
    }
}
