package com.artifact.visor

import android.graphics.BlendMode
import android.graphics.ColorSpace
import android.graphics.Paint
import androidx.annotation.DrawableRes
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.colorspace.ColorSpaces
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.Dp
import com.artifact.visor.core.Euclid
import com.artifact.visor.core.HexColor

/** Hex colors are read as Display P3, as on the iPhone. */
fun p3(hex: String?): Euclid.P3? = hex?.let { HexColor(it) }?.let { Euclid.P3(it.red, it.green, it.blue) }

/**
 * The color for `Paint.setColor(long)`, which keeps Display P3. Compose's own paints and tints take
 * sRGB ints, so anything colored by a tone is drawn with this.
 */
fun Euclid.P3.pack(shade: Double = 1.0, alpha: Double = 1.0): Long = android.graphics.Color.pack(
    (red * shade).toFloat(), (green * shade).toFloat(), (blue * shade).toFloat(), alpha.toFloat(), displayP3,
)

private val displayP3 = ColorSpace.get(ColorSpace.Named.DISPLAY_P3)

/** For Compose, which narrows it to sRGB when it draws: use it for neutrals. */
val Euclid.P3.color: Color get() = Color(red.toFloat(), green.toFloat(), blue.toFloat(), 1f, ColorSpaces.DisplayP3)

/** Paints whatever the content covers in one Display P3 color. */
fun Modifier.tinted(c: Euclid.P3): Modifier = drawWithContent {
    drawIntoCanvas {
        val canvas = it.nativeCanvas
        canvas.saveLayer(null, null)
        drawContent()
        canvas.drawPaint(Paint().apply { setColor(c.pack()); blendMode = BlendMode.SRC_IN })
        canvas.restore()
    }
}

/** The Mac panel's text colors on black. */
object Ink {
    val strong = Color.White
    val textP3 = Euclid.color(Euclid.Hue.neutral, 150)
    /** A step lighter than the Mac's 600, which is too dark to read at arm's length outdoors. */
    val dimP3 = Euclid.color(Euclid.Hue.neutral, 500)
    val text = textP3.color
    val dim = dimP3.color
    val line = Euclid.color(Euclid.Hue.neutral, 900).color
}

/** The Android drawing for each SF Symbols name `StateLook` gives. */
object Symbols {
    /** Drawn for a name with no entry, so a new state still shows something. */
    @DrawableRes val fallback = R.drawable.ic_help

    val all: Map<String, Int> = mapOf(
        "flag" to R.drawable.ic_flag,
        "ellipsis.bubble" to R.drawable.ic_sms,
        "exclamationmark.triangle" to R.drawable.ic_warning,
        "clock" to R.drawable.ic_schedule,
        "xmark" to R.drawable.ic_close,
        "circle.slash" to R.drawable.ic_block,
        "checkmark" to R.drawable.ic_check,
        "lock" to R.drawable.ic_lock,
        "questionmark" to R.drawable.ic_question_mark,
        "checklist" to R.drawable.ic_checklist,
        "eye" to R.drawable.ic_visibility,
        "key" to R.drawable.ic_key,
        "xmark.circle" to R.drawable.ic_cancel,
        "hourglass" to R.drawable.ic_hourglass_empty,
        "wifi.slash" to R.drawable.ic_wifi_off,
        "arrow.triangle.merge" to R.drawable.ic_merge,
        "pause" to R.drawable.ic_pause,
        "gauge.with.dots.needle.67percent" to R.drawable.ic_speed,
        "square.stack" to R.drawable.ic_stacks,
        "arrow.triangle.branch" to R.drawable.ic_call_split,
        "circle.dotted" to R.drawable.ic_circle_dotted,
        "stop" to R.drawable.ic_stop,
        "exclamationmark.circle" to R.drawable.ic_error,
        "clock.badge.exclamationmark" to R.drawable.ic_running_with_errors,
        "forward" to R.drawable.ic_fast_forward,
        "calendar" to R.drawable.ic_calendar_today,
        "arrow.up.forward.square" to R.drawable.ic_open_in_new,
        "moon.zzz" to R.drawable.ic_bedtime,
    )

    @DrawableRes fun of(name: String): Int = all[name] ?: fallback
}

@Composable
fun Glyph(@DrawableRes id: Int, color: Euclid.P3, label: String?, size: Dp, modifier: Modifier = Modifier) =
    Icon(painterResource(id), label, modifier.size(size).tinted(color), tint = Color.White)
