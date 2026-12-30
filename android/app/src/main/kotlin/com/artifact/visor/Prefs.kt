package com.artifact.visor

import android.content.Context
import android.content.SharedPreferences
import com.artifact.visor.core.ActivityDirectory
import com.artifact.visor.core.ActivityFilter
import com.artifact.visor.core.ActivityIcon
import com.artifact.visor.core.ActivityItem
import com.artifact.visor.core.ActivitySort
import com.artifact.visor.core.AgentMark
import com.artifact.visor.core.BoardSummary
import com.artifact.visor.core.JSONValue
import com.artifact.visor.core.NoticeSound
import com.artifact.visor.core.PhoneLink
import com.artifact.visor.core.RowText
import com.artifact.visor.core.StateLook
import com.artifact.visor.core.VisorConfig
import com.artifact.visor.core.currentDate
import com.artifact.visor.core.instantOf
import com.artifact.visor.core.timeIntervalSince1970
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import java.io.File
import java.security.MessageDigest
import java.time.Instant
import java.util.Base64

/** Settings and the last board, which the app and its widget both read. */
object Prefs {
    const val defaultServer = "https://mux.blue-sun.ts.net"
    lateinit var defaults: SharedPreferences
        private set

    fun open(context: Context) {
        defaults = context.getSharedPreferences("visor", Context.MODE_PRIVATE)
    }

    private fun set(key: String, value: String?) = defaults.edit().putString(key, value).apply()

    var server: String
        get() = defaults.getString("server", null) ?: defaultServer
        set(v) = set("server", v)

    /** The person whose items are shown, by directory id; null shows everyone's. */
    var person: String?
        get() = defaults.getString("person", null)
        set(v) = set("person", v)

    /** Whether someone has chosen whose items the server shows, everyone's included. */
    var personAsked: Boolean
        get() = defaults.getBoolean("personAsked", false)
        set(v) = defaults.edit().putBoolean("personAsked", v).apply()

    var sort: ActivitySort
        get() = defaults.getString("sort", null)?.let(ActivitySort::fromRawValue) ?: ActivitySort.status
        set(v) = set("sort", v.rawValue)

    var showBackground: Boolean
        get() = defaults.getBoolean("showBackground", false)
        set(v) = defaults.edit().putBoolean("showBackground", v).apply()

    var showCI: Boolean
        get() = defaults.getBoolean("showCI", false)
        set(v) = defaults.edit().putBoolean("showCI", v).apply()

    /** Whether the person has been asked to allow notifications: once, and then Settings has a row for it. */
    var notifyAsked: Boolean
        get() = defaults.getBoolean("notifyAsked", false)
        set(v) = defaults.edit().putBoolean("notifyAsked", v).apply()

    var sound: NoticeSound
        get() = defaults.getString("notify.sound", null)?.let(NoticeSound::fromRawValue) ?: NoticeSound.standard
        set(v) = set("notify.sound", v.rawValue)

    /** How many sets of notification channels there have been; the number is in their ids. */
    var channels: Int
        get() = defaults.getInt("channels", 0)
        set(v) = defaults.edit().putInt("channels", v).apply()

    val filter: ActivityFilter get() = ActivityFilter(showCI = showCI, showBackground = showBackground, person = person)

    fun source(): VisorConfig.Source = VisorConfig.Source.activity("server", server)
    val serverHost: String get() = server.toHttpUrlOrNull()?.host ?: server

    /** The failures the person cleared, as `ActivityStore` keeps them. */
    var cleared: Map<String, String>
        get() = (defaults.getString("cleared", null)?.let(JSONValue::parse) as? JSONValue.object_)?.value.orEmpty()
            .mapNotNull { (k, v) -> v.stringValue?.let { k to it } }.toMap()
        set(v) = set("cleared", JSONValue.object_(v.mapValues { JSONValue.string(it.value) }).encodedString())

    /** The board as last seen, for a widget that can't reach the server. */
    var board: Board?
        get() = defaults.getString("board", null)?.let(JSONValue::parse)?.let(Board::fromJSON)
        set(v) = set("board", v?.toJSON()?.encodedString())
}

/** What the widget draws: the summary and the first rows, with private items' words hidden. */
data class Board(
    val summary: BoardSummary,
    val rows: List<Row>,
    val at: Instant,
    /** Demo items: the widget must not replace them with the server's. */
    val demo: Boolean = false,
) {
    data class Row(
        val id: String,
        val title: String,
        val line: String,
        val light: String? = null,
        /** How the light beats, a `StateLook.LED.name`. */
        val beat: String? = null,
        val tone: String,
        val symbol: String? = null,
        /** The icon's name in [IconFiles], and whether it takes a tint. */
        val icon: String? = null,
        val template: Boolean = true,
        /** The template's own color; null takes the text's. */
        val tint: String? = null,
        /** The title's leading emoji, drawn in place of a missing icon and gone from the title. */
        val emoji: String? = null,
        /**
         * Where a tap goes. Null for a private row, whose tap opens the board: it must be revealed
         * there first (2.7).
         */
        val url: String? = null,
        val web: String? = null,
    ) {
        val led: StateLook.LED
            get() = if (light == null) StateLook.LED.none else beat?.let { StateLook.LED(it) } ?: StateLook.LED.steady(1.0)

        /** The widget's link for this row. */
        val link: String? get() = if (url == null && web == null) "visor://open" else PhoneLink.item(id)

        internal fun toJSON(): JSONValue = JSONValue.object_(buildMap {
            fun put(k: String, v: String?) { if (v != null) put(k, JSONValue.string(v)) }
            put("id", id); put("title", title); put("line", line); put("light", light); put("beat", beat)
            put("tone", tone); put("symbol", symbol); put("icon", icon); put("template", JSONValue.bool(template))
            put("tint", tint); put("emoji", emoji); put("url", url); put("web", web)
        })
    }

    /** `at` is epoch seconds. */
    fun toJSON(): JSONValue = JSONValue.object_(mapOf(
        "summary" to summary.toJSON(), "rows" to JSONValue.array(rows.map { it.toJSON() }),
        "at" to JSONValue.number(at.timeIntervalSince1970), "demo" to JSONValue.bool(demo),
    ))

    companion object {
        const val maxRows = 8

        operator fun invoke(items: List<ActivityItem>, directory: ActivityDirectory, at: Instant = currentDate(), demo: Boolean = false): Board {
            // The most urgent first, then the rest in the list's order.
            val lit = BoardSummary.urgent(items.filter { StateLook(it).led.isLit })
            val keys = lit.mapTo(HashSet()) { it.key }
            return Board(BoardSummary(items), (lit + items.filter { it.key !in keys }).take(maxRows).map { row(it, directory) }, at, demo)
        }

        private fun row(item: ActivityItem, directory: ActivityDirectory): Row {
            val look = StateLook(item)
            val icon = RowIcon.of(item, directory)
            val emoji = if (icon == null && !item.isPrivate) RowText.prefixEmoji(item.title) else null
            return Row(
                id = item.key,
                title = if (item.isPrivate) RowText.privateTitle else emoji?.rest ?: item.title,
                line = listOfNotNull(item.project, BoardSummary.line(item) ?: item.state.rawValue).joinToString(" · "),
                light = if (look.led.isLit) look.ledTone.rawValue else null,
                beat = look.led.name, tone = look.rowTone.rawValue, symbol = look.symbol,
                icon = icon?.file, template = icon?.templateFromURL ?: true,
                tint = (icon?.tint(item) as? ActivityIcon.Tint.hex)?.value,
                emoji = emoji?.emoji,
                url = if (item.isPrivate) null else item.url, web = if (item.isPrivate) null else item.webURL,
            )
        }

        /** Null when the summary, the rows or a row can't be read. */
        fun fromJSON(v: JSONValue): Board? {
            val rows = (v["rows"] as? JSONValue.array)?.value ?: return null
            return Board(
                v["summary"]?.let(BoardSummary::fromJSON) ?: return null,
                rows.map { r ->
                    fun s(k: String) = r[k]?.stringValue
                    Row(s("id") ?: return null, s("title") ?: return null, s("line") ?: return null, s("light"), s("beat"),
                        s("tone") ?: return null, s("symbol"), s("icon"), (r["template"] as? JSONValue.bool)?.value ?: true,
                        s("tint"), s("emoji"), s("url"), s("web"))
                },
                instantOf(v["at"]?.numberValue ?: return null),
                (v["demo"] as? JSONValue.bool)?.value == true,
            )
        }
    }
}

/** Which icon a row draws: its own, else its agent's mark, else its project's (the Mac's `ItemIconView` order). */
object RowIcon {
    fun of(item: ActivityItem, directory: ActivityDirectory): ActivityIcon? {
        item.icon?.let { return it }
        AgentMark.match(item.source)?.let { return mark(it) }
        val p = item.project?.let { directory.projects[it] } ?: return null
        return p.icon ?: p.symbol?.let { ActivityIcon(it.url, template = true, color = it.color ?: p.color) }
    }

    fun mark(m: AgentMark): ActivityIcon = ActivityIcon(svgURL(m.svg), template = true)

    fun svgURL(svg: String): String = "data:image/svg+xml;base64," + Base64.getEncoder().encodeToString(svg.toByteArray())
}

/** The drawn icon's file name: a hash of its URL. */
val ActivityIcon.file: String
    get() = MessageDigest.getInstance("SHA-256").digest(url.toByteArray()).take(16).joinToString("") { "%02x".format(it) } + ".png"

/** Icons drawn by the app, as PNGs where the widget finds them. */
object IconFiles {
    private lateinit var folder: File

    fun open(context: Context) {
        folder = File(context.cacheDir, "icons")
    }

    fun file(name: String): File = File(folder, name)

    /** Written beside its place and then moved there, so a reader never sees half a file. */
    fun write(name: String, png: ByteArray) {
        folder.mkdirs()
        val part = File.createTempFile("icon", null, folder)
        part.writeBytes(png)
        if (!part.renameTo(file(name))) part.delete()
    }
}
