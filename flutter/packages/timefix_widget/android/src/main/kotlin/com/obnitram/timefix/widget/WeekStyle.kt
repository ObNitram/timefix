package com.obnitram.timefix.widget

import android.content.Context
import android.graphics.Paint
import android.graphics.Typeface
import kotlin.math.ceil
import kotlin.math.roundToInt

/** Sizes in pixels on the screen of [context], for the size of text chosen by the user. */
internal class WeekStyle(context: Context) {
    private val density = context.resources.displayMetrics.density

    /** Beyond that, the columns are too narrow for the text to be of any use. */
    private val textScale = context.resources.configuration.fontScale.coerceIn(0.85f, 1.3f)

    val title = Font(20f, "sans-serif")
    val weekday = Font(11f, "sans-serif-medium")
    val dayNumber = Font(14f, "sans-serif")
    val hour = Font(10f, "sans-serif")
    val mark = Font(10.5f, "sans-serif-medium")
    val event = Font(10.5f, "sans-serif-medium")
    val eventTime = Font(10f, "sans-serif")

    fun dp(value: Float): Int = (value * density).roundToInt()

    /** [value] dp, more when the text is bigger. */
    fun textDp(value: Float): Int = (value * density * textScale).roundToInt()

    /** The fonts of the layouts: the launcher draws them as this process measures them. */
    inner class Font(dp: Float, family: String) {
        private val typeface = Typeface.create(family, Typeface.NORMAL)

        /** In pixels: sizes in "sp" would grow without limit. */
        val size = dp * density * textScale
        val lineHeight = paint(size).fontMetricsInt.run { descent - ascent }

        fun widthOf(text: String): Int = widthOf(text, size)

        /** Whether [text] is not wider than [width], if needed with letters of [smallest] dp. */
        fun fits(text: String, width: Int, smallest: Float): Boolean = widthOf(text, smallest * density) <= width

        /** The size at which [text] is not wider than [width], at least [smallest] dp. */
        fun sizeFor(text: String, width: Int, smallest: Float): Float {
            var fitting = size
            while (widthOf(text, fitting) > width && fitting > smallest * density) fitting -= density / 2
            return fitting
        }

        /** [text] without what could not be seen on [width]: the message to the launcher must stay small. */
        fun startOf(text: String, width: Int): String =
            text.take(paint(size).breakText(text, true, width.toFloat(), null) + 2)

        private fun widthOf(text: String, size: Float) = ceil(paint(size).measureText(text)).toInt()

        private fun paint(size: Float) = Paint(Paint.ANTI_ALIAS_FLAG).also {
            it.typeface = typeface
            it.textSize = size
        }
    }
}
