package com.obnitram.timefix.widget

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.IOException

/** Channel used by week_widget.dart, in every isolate. */
class TimefixWidgetPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var context: Context
    private var channel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "timefix/widget").also { it.setMethodCallHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "update" -> update(call.arguments as String, result)
            "canPin" -> result.success(WeekWidgets(context).canPin())
            "pin" -> result.success(WeekWidgets(context).pin())
            else -> result.notImplemented()
        }
    }

    private fun update(json: String, result: MethodChannel.Result) = WeekWidgetProvider.inBackground {
        val error = try {
            WeekWidgets(context).update(json)
            null
        } catch (e: IOException) {
            Log.e(TAG, "The week cannot be stored", e)
            e
        }
        Handler(Looper.getMainLooper()).post {
            if (error == null) result.success(null) else result.error("storage", error.message, null)
        }
    }
}
