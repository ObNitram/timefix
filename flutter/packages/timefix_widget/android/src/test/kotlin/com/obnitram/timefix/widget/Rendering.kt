package com.obnitram.timefix.widget

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Rect
import android.util.SizeF
import android.view.View
import android.view.View.MeasureSpec
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.RemoteViews
import org.robolectric.Robolectric
import org.robolectric.RuntimeEnvironment
import java.io.File

/** The [views] as the launcher shows them, at a [size] in dp. */
internal fun show(views: RemoteViews, size: SizeF): View {
    val launcher = Robolectric.buildActivity(Activity::class.java).setup().get()
    val density = launcher.resources.displayMetrics.density
    val host = FrameLayout(launcher)
    host.addView(views.apply(launcher, host))
    fun exactly(dp: Float) = MeasureSpec.makeMeasureSpec(Math.round(dp * density), MeasureSpec.EXACTLY)
    host.measure(exactly(size.width), exactly(size.height))
    host.layout(0, 0, host.measuredWidth, host.measuredHeight)
    return host
}

/** All the views under this one, itself included. */
internal fun View.all(): List<View> =
    listOf(this) + if (this is ViewGroup) (0 until childCount).flatMap { getChildAt(it).all() } else emptyList()

/** Place of [view] in this one. */
internal fun ViewGroup.boxOf(view: View) =
    Rect(0, 0, view.width, view.height).also { offsetDescendantRectToMyCoords(view, it) }

/** Writes what [view] looks like in the folder of the build, that the CI keeps. */
internal fun picture(view: View, name: String, margin: Int = 24) {
    val bitmap = Bitmap.createBitmap(view.width + 2 * margin, view.height + 2 * margin, Bitmap.Config.ARGB_8888)
    val canvas = Canvas(bitmap)
    if (margin > 0) canvas.drawColor(0xFF7A8FA6.toInt())
    canvas.translate(margin.toFloat(), margin.toFloat())
    view.draw(canvas)
    val folder = File(System.getProperty("renderings")!!).apply { mkdirs() }
    File(folder, "$name-api${RuntimeEnvironment.getApiLevel()}.png").outputStream()
        .use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
}
