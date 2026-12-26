package com.artifact.visor

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.ImageDecoder
import androidx.compose.foundation.Image
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.artifact.visor.core.ActivityIcon
import com.artifact.visor.core.ActivityItem
import com.artifact.visor.core.Euclid
import com.artifact.visor.core.RowText
import com.caverock.androidsvg.PreserveAspectRatio
import com.caverock.androidsvg.SVG
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import okhttp3.Request
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.util.Base64

/**
 * Loads icons once per URL and keeps them as PNGs where the widget finds them. Android can't
 * decode SVG, so AndroidSVG draws those; it fetches nothing a file refers to.
 */
object Icons {
    class Loaded(val image: ImageBitmap, val svg: Boolean)

    private const val side = 144
    private const val maxBytes = 2_000_000
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val tasks = HashMap<String, Deferred<Loaded?>>()

    init {
        // An entity that expands into others could otherwise fill the memory.
        SVG.setInternalEntitiesEnabled(false)
    }

    /** Call on the main thread. */
    suspend fun load(icon: ActivityIcon): Loaded? {
        val t = tasks.getOrPut(icon.url) { scope.async { runCatching { fetch(icon) }.getOrNull() } }
        val r = t.await()
        // A failure is tried again the next time the row appears.
        if (r == null) tasks.remove(icon.url, t)
        return r
    }

    private fun fetch(icon: ActivityIcon): Loaded? {
        val data = bytes(icon.url)?.takeIf { it.size <= maxBytes } ?: return null
        val svg = isSVG(data)
        val image = if (svg) draw(data) else decode(data)
        val png = ByteArrayOutputStream().also { image.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
        runCatching { IconFiles.write(icon.file, png) }
        return Loaded(image.asImageBitmap(), svg)
    }

    private fun bytes(url: String): ByteArray? = when (url.substringBefore(':').lowercase()) {
        "data" -> dataURL(url)
        "http", "https" -> Net.icons.newCall(Request.Builder().url(url).build()).execute().use { r ->
            val body = r.body?.source()
            // One byte past the limit is enough to know it is too large.
            if (r.code != 200 || body == null || body.request(maxBytes + 1L)) null else body.readByteArray()
        }
        else -> null
    }

    internal fun isSVG(data: ByteArray): Boolean = "<svg" in String(data, 0, minOf(data.size, 1024))

    /** The bytes of a `data:` URL, base64 or percent-encoded. */
    internal fun dataURL(url: String): ByteArray? {
        val comma = url.indexOf(',')
        if (comma < 0) return null
        val raw = unescape(url.substring(comma + 1))
        if (!url.substring(0, comma).endsWith(";base64", ignoreCase = true)) return raw
        return try { Base64.getMimeDecoder().decode(raw) } catch (_: IllegalArgumentException) { null }
    }

    private fun unescape(s: String): ByteArray {
        val b = s.toByteArray()
        val out = ByteArrayOutputStream(b.size)
        var i = 0
        while (i < b.size) {
            val n = if (b[i] == '%'.code.toByte() && i + 2 < b.size) String(b, i + 1, 2).toIntOrNull(16) else null
            if (n == null) out.write(b[i].toInt()) else { out.write(n); i += 2 }
            i++
        }
        return out.toByteArray()
    }

    private fun decode(data: ByteArray): Bitmap =
        ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(data))) { d, info, _ ->
            d.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            val scale = side.toDouble() / maxOf(info.size.width, info.size.height)
            if (scale < 1) d.setTargetSize(maxOf(1, (info.size.width * scale).toInt()), maxOf(1, (info.size.height * scale).toInt()))
        }

    private fun draw(data: ByteArray): Bitmap {
        val svg = SVG.getFromInputStream(data.inputStream())
        if (svg.documentViewBox == null && svg.documentWidth > 0 && svg.documentHeight > 0) {
            svg.setDocumentViewBox(0f, 0f, svg.documentWidth, svg.documentHeight)
        }
        svg.setDocumentWidth("100%")
        svg.setDocumentHeight("100%")
        svg.documentPreserveAspectRatio = PreserveAspectRatio.LETTERBOX
        return Bitmap.createBitmap(side, side, Bitmap.Config.ARGB_8888).also { svg.renderToCanvas(Canvas(it)) }
    }
}

/**
 * An item's icon: a template takes the tint `ActivityIcon.tint` names; a picture gets app-icon
 * corners. With none, the first letter of the project or title in a line square.
 */
@Composable
fun IconView(icon: ActivityIcon?, item: ActivityItem, modifier: Modifier = Modifier) {
    var loaded by remember(icon?.url) { mutableStateOf<Icons.Loaded?>(null) }
    var missing by remember(icon?.url) { mutableStateOf(false) }
    LaunchedEffect(icon?.url) {
        if (icon == null) return@LaunchedEffect
        loaded = Icons.load(icon)
        missing = loaded == null
    }
    Box(modifier.clearAndSetSemantics {}, Alignment.Center) {
        val l = loaded
        if (icon != null && l != null) {
            val look = when {
                icon.isTemplate(l.svg) -> Modifier.tinted(tint(icon, item))
                l.svg -> Modifier
                else -> Modifier.clip(RoundedCornerShape(9.dp))
            }
            Image(l.image, null, Modifier.fillMaxSize().then(look))
        } else if (icon == null || missing) {
            Box(Modifier.fillMaxSize().padding(4.dp).border(2.5.dp, Ink.dim, RoundedCornerShape(6.dp)), Alignment.Center) {
                Text(initial(item), color = Ink.dim, fontSize = 14.sp, lineHeight = 14.sp, fontWeight = FontWeight.SemiBold)
            }
        }
    }
}

internal fun initial(item: ActivityItem): String {
    val name = item.project?.ifEmpty { null } ?: if (item.isPrivate) RowText.privateTitle else item.title
    return name.firstOrNull(Char::isLetterOrDigit)?.uppercase() ?: ""
}

private fun tint(icon: ActivityIcon, item: ActivityItem): Euclid.P3 {
    val own = (icon.tint(item) as? ActivityIcon.Tint.hex)?.let { p3(it.value) }
    return own ?: if (item.state == ActivityItem.State.idle) Ink.dimP3 else Ink.textP3
}
