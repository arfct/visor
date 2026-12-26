package com.artifact.visor

import android.graphics.BlendMode
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.Shader
import android.provider.Settings
import android.database.ContentObserver
import android.os.Handler
import android.os.Looper
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.Spacer
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.artifact.visor.core.ActivityItem
import com.artifact.visor.core.BoardSummary
import com.artifact.visor.core.Euclid
import com.artifact.visor.core.LEDWave
import com.artifact.visor.core.StateLook

/** The clock every light reads: seconds since 2001, as `timeIntervalSinceReferenceDate`, so all of a person's screens beat together. */
private fun wallClock(): Double = System.currentTimeMillis() / 1000.0 - 978_307_200

/** The wall clock at each frame while [running]. Read it only when drawing, so a frame doesn't recompose. */
@Composable
fun rememberWallClock(running: Boolean): State<Double> {
    val t = remember { mutableDoubleStateOf(wallClock()) }
    LaunchedEffect(running) { while (running) withFrameNanos { t.doubleValue = wallClock() } }
    return t
}

/** Whether Android's "Remove animations" is on. */
@Composable
fun rememberStill(): Boolean {
    val resolver = LocalContext.current.contentResolver
    fun read() = Settings.Global.getFloat(resolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
    var still by remember { mutableStateOf(read()) }
    DisposableEffect(resolver) {
        val o = object : ContentObserver(Handler(Looper.getMainLooper())) {
            override fun onChange(selfChange: Boolean) { still = read() }
        }
        resolver.registerContentObserver(Settings.Global.getUriFor(Settings.Global.ANIMATOR_DURATION_SCALE), false, o)
        still = read()
        onDispose { resolver.unregisterContentObserver(o) }
    }
    return still
}

private fun motion(still: Boolean) = if (still) LEDWave.Motion.still else LEDWave.Motion.full

/** Draws in dp on the platform canvas, whose paints keep Display P3. */
private inline fun DrawScope.native(draw: Canvas.() -> Unit) = drawIntoCanvas {
    val c = it.nativeCanvas
    c.save()
    c.scale(density, density)
    c.draw()
    c.restore()
}

private class Light(val led: StateLook.LED, val color: Euclid.P3, val group: Int) {
    val core: Euclid.P3 = Euclid.P3(mix(color.red), mix(color.green), mix(color.blue))
    private fun mix(v: Double) = 0.7 + 0.3 * v
}

private fun lights(items: List<ActivityItem>): List<Light> {
    val lit = BoardSummary.urgent(items.filter { StateLook(it).led.isLit }).take(24)
    val each = if (lit.size <= 5) 3 else if (lit.size <= 9) 2 else 1
    return lit.flatMapIndexed { n, item ->
        val look = StateLook(item)
        List(each) { Light(look.led, p3(item.color) ?: look.ledTone.led, n) }
    }
}

/**
 * The lights across the top of the screen: each lit item gets one to three LEDs, beating on the
 * clock the Mac's notch and the SidePulse use (`LEDWave`), with their light falling below.
 */
@Composable
fun LightStrip(items: List<ActivityItem>, clock: State<Double>, still: Boolean, modifier: Modifier = Modifier) {
    val lights = remember(items) { lights(items) }
    val bar = remember { Paint(Paint.ANTI_ALIAS_FLAG) }
    val glow = remember { Paint(Paint.ANTI_ALIAS_FLAG).apply { blendMode = BlendMode.PLUS } }
    Spacer(modifier.drawBehind {
        val last = lights.lastOrNull() ?: return@drawBehind
        val t = clock.value
        val width = size.width / density
        val groups = last.group + 1
        val gap = 10f
        val between = 4f
        val gaps = (groups - 1) * gap + (lights.size - groups) * between
        val w = minOf(26f, (width - 48 - gaps) / lights.size)
        var x = (width - (w * lights.size + gaps)) / 2
        native {
            lights.forEachIndexed { n, l ->
                val mid = x + w / 2
                val level = LEDWave.level(l.led, slot = (mid - width / 2) / 18.0, t = t, motion = motion(still))
                val r = w * 1.4f + 22
                glow.shader = RadialGradient(
                    0f, 0f, r,
                    longArrayOf(l.color.pack(alpha = 0.5 * level), l.color.pack(alpha = 0.16 * level), l.color.pack(alpha = 0.0)),
                    floatArrayOf(0f, 0.4f, 1f), Shader.TileMode.CLAMP,
                )
                save()
                // Nothing shines above the bar.
                clipRect(0f, 0f, width, size.height / density)
                translate(mid, 2f)
                scale(1f, 1.5f)
                drawCircle(0f, 0f, r, glow)
                restore()
                bar.setColor((if (level > 0.5) l.core else l.color).pack(StateLook.shade(level)))
                drawRoundRect(x, 0f, x + w, 4f, 2f, 2f, bar)
                x += w + if (n + 1 < lights.size && lights[n + 1].group != l.group) gap else between
            }
        }
    })
}

/** A row's three lights, beating in step with the strip. */
@Composable
fun RowLights(item: ActivityItem, clock: State<Double>, still: Boolean) {
    val look = StateLook(item)
    val lit = look.led.isLit
    val color = if (lit) p3(item.color) ?: look.ledTone.led else look.rowTone.led
    val paint = remember { Paint(Paint.ANTI_ALIAS_FLAG) }
    Spacer(Modifier.size(4.dp, 42.dp).drawBehind {
        native {
            for (n in 0..2) {
                val level = if (lit) LEDWave.level(look.led, slot = n.toDouble(), t = clock.value, motion = motion(still)) else 0.0
                paint.setColor(color.pack(if (lit) StateLook.shade(level) else 0.6))
                if (level > 0) paint.setShadowLayer(8f, 0f, 0f, color.pack(alpha = 0.7 * level)) else paint.clearShadowLayer()
                drawRoundRect(0f, n * 15f, 4f, n * 15f + 12, 2f, 2f, paint)
            }
        }
    })
}
