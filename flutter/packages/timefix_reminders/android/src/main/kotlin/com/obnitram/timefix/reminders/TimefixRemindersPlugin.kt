package com.obnitram.timefix.reminders

import android.app.KeyguardManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

/** Channel used by notifications_reminder_platform.dart, in every isolate. */
class TimefixRemindersPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var context: Context
    private var channel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "timefix/alarms").also { it.setMethodCallHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val alarms = Alarms(context)
        when (call.method) {
            "schedule" -> {
                val options = AlarmOptions(JSONObject(call.argument<Map<String, Any?>>("options").orEmpty()))
                val planned = call.argument<List<Map<String, Any?>>>("alarms").orEmpty()
                alarms.plan(options, planned.map { Alarm.of(JSONObject(it)) })
                result.success(null)
            }
            "cancel" -> {
                call.argument<List<Int>>("ids").orEmpty().forEach(alarms::stop)
                result.success(null)
            }
            "stop" -> {
                call.argument<Int>("id")?.let(alarms::stop)
                result.success(null)
            }
            "expire" -> {
                call.argument<Int>("id")?.let(alarms::expire)
                result.success(null)
            }
            "ringing" -> result.success(alarms.ringing().map { it.payload })
            "takeSnoozes" -> result.success(alarms.takeSnoozed().map { it.payload })
            "areScheduled" -> {
                val ids = call.argument<List<Int>>("ids").orEmpty()
                result.success(ids.all { alarms.isArmed(it) || isNotificationScheduled(it) })
            }
            "canUseFullScreenIntent" -> result.success(
                Build.VERSION.SDK_INT < 34 ||
                    context.getSystemService(NotificationManager::class.java).canUseFullScreenIntent())
            "isDeviceLocked" -> {
                val keyguard = context.getSystemService(KeyguardManager::class.java)
                result.success(keyguard.isKeyguardLocked && keyguard.isKeyguardSecure)
            }
            else -> result.notImplemented()
        }
    }

    /** Whether flutter_local_notifications still has the notification [id] to show. */
    private fun isNotificationScheduled(id: Int): Boolean {
        val receiver = Intent().setClassName(
            context, "com.dexterous.flutterlocalnotifications.ScheduledNotificationReceiver")
        val flags = PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE
        return PendingIntent.getBroadcast(context, id, receiver, flags) != null
    }
}
