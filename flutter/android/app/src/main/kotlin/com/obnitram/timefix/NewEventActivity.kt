package com.obnitram.timefix

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/**
 * Receives new events from other apps, .ics files and the launcher's shortcut,
 * and passes them on to [MainActivity]. Started directly, the latter would
 * open a second copy of the app inside the other app's task.
 */
class NewEventActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) {
            when (intent.action) {
                Intent.ACTION_INSERT, Intent.ACTION_EDIT -> forward()
                Intent.ACTION_VIEW -> try {
                    // The right to read the file ends with this activity.
                    forward(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                } catch (e: SecurityException) {
                    // This app never had it: MainActivity says the file is unreadable.
                    forward()
                }
            }
        }
        finish()
    }

    private fun forward(extraFlags: Int = 0) {
        val flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or
            Intent.FLAG_ACTIVITY_SINGLE_TOP
        startActivity(Intent(intent).setClass(this, MainActivity::class.java).setFlags(flags or extraFlags))
    }
}
