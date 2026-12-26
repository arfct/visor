package com.artifact.visor.core

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import okhttp3.HttpUrl
import java.math.BigDecimal
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.time.Instant
import java.time.OffsetDateTime
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit

/**
 * One unit of work Visor shows: an agent turn, a build, a job. The item model of
 * docs/protocol.md section 2. Its identity is ([origin], [source], [id]).
 *
 * Swift mutates a copy of the struct; here `copy(...)` makes one. [pinned] and [pinIndex] are both
 * read from [pin]; change them with [withPinned] and [withPinIndex].
 */
data class ActivityItem(
    val id: String,
    /** The producer within the origin. Set by the store or the push path when absent. */
    val source: String,
    val title: String,
    val detail: String? = null,
    val project: String? = null,
    val state: State,
    /** 0...1 when the source knows it. */
    val progress: Double? = null,
    /** Opened when the item is clicked: an app deep link, https URL, or file URL. */
    val url: String? = null,
    /** Fallback when [url] can't be opened (an app link with the app missing). */
    val webURL: String? = null,
    /** The LED's color as a hex string. When absent or unreadable, the LED takes the state's color. */
    val color: String? = null,
    val icon: ActivityIcon? = null,
    val updatedAt: Instant = currentDate(),
    /** The host where the item is observed. Set to the receiver's origin when absent. */
    val origin: String = "",
    /** Relays the item passed through, first relay first. */
    val via: List<String>? = null,
    val kind: String? = null,
    val tool: String? = null,
    val platform: String? = null,
    val parent: String? = null,
    val parentSource: String? = null,
    val parentOrigin: String? = null,
    val summary: List<String>? = null,
    val ask: String? = null,
    val people: List<String>? = null,
    /** Why the item is in its state (3.2), as received. Unknown strings pass through unchanged. */
    val reason: String? = null,
    /** The item this one also is, in another source of the same origin (3.5). */
    val sameAs: SameAs? = null,
    val stateSince: Instant? = null,
    val links: List<Link>? = null,
    val model: String? = null,
    val cwd: String? = null,
    val branch: String? = null,
    val startedAt: Instant? = null,
    val endedAt: Instant? = null,
    /** Seconds after [updatedAt] at which the receiver drops the item. */
    val ttl: Double? = null,
    /** When the item expects to pick up again: the end of a rate limit, snooze or schedule. */
    val resumeAt: Instant? = null,
    /** How many child items are in each state, by state name. Not drawn. */
    val children: Map<String, Int>? = null,
    /**
     * The item's content is private: the row shows a generic title and hides [detail], [summary]
     * and [ask] until clicked. Sent only when true.
     */
    val isPrivate: Boolean = false,
    /** The item produced output after the person last looked at it. Sent only when true. */
    val unread: Boolean = false,
    /** Null when the item isn't pinned. */
    val pin: Pin? = null,
    /** Items this one refers to, at most [maxRefs]. Not drawn. */
    val refs: List<Ref>? = null,
    val meta: Map<String, JSONValue>? = null,
) {
    /** The ten states of protocol section 3, in display order. */
    enum class State(val rawValue: String) {
        userAction("user_action"), needsInput("needs_input"), blocked("blocked"), running("running"), queued("queued"),
        waiting("waiting"), failed("failed"), cancelled("cancelled"), done("done"), idle("idle");

        /** The state as written for a client that accepts [accepting] beyond the base seven (3.4). */
        fun downgraded(accepting: Set<State>): State = if (this in accepting) this else fallback[this] ?: this

        /** The five states Visor had before v1, for `GET /v1/items` (protocol section 6). */
        val legacy: State
            get() = when (this) {
                userAction, needsInput, blocked -> waiting
                queued -> running
                cancelled -> done
                else -> this
            }

        /** `user_action`, `needs_input` and `blocked`: a person must act. */
        val needsAttention: Boolean get() = this == userAction || this == needsInput || this == blocked

        /** `done`, `failed`, `cancelled`: the item's work is over. */
        val isTerminal: Boolean get() = this == done || this == failed || this == cancelled

        /** Counted as active: anything not idle and not finished. */
        val isActive: Boolean get() = this != idle && !isTerminal

        /** Display order: section 3. */
        val rank: Int get() = ordinal

        companion object {
            val allCases: List<State> get() = entries

            /** The seven states of the first v1 release, which every v1 client knows (3.4). */
            val base: Set<State> = setOf(needsInput, blocked, running, waiting, idle, done, failed)

            /** Extended states and what a server sends in their place to a client that did not ask (3.4). */
            val fallback: Map<State, State> = mapOf(queued to running, cancelled to done, userAction to needsInput)

            /** Aliases of 3.1, keyed with `-` written as `_`. */
            internal val aliases: Map<String, State> = mapOf(
                "asking" to needsInput, "input_required" to needsInput,
                "working" to running, "busy" to running, "in_progress" to running,
                "pending" to queued, "starting" to queued, "submitted" to queued,
                "ended" to done, "finished" to done, "completed" to done, "success" to done,
                "error" to failed, "crashed" to failed, "failure" to failed,
                "canceled" to cancelled, "aborted" to cancelled,
            )
            private val byRaw = entries.associateBy { it.rawValue }

            /** The state with exactly this wire name. */
            fun fromRawValue(raw: String): State? = byRaw[raw]

            /** Reads a state with the aliases of 3.1, case-insensitively, `-` and `_` alike. Unknown values are `idle`. */
            fun parsing(raw: String): State {
                val s = raw.trimWhitespaces().lowercase().replace("-", "_")
                return byRaw[s] ?: aliases[s] ?: idle
            }
        }
    }

    /** The reason vocabulary of 3.2: why an item is in its state. */
    enum class Reason(val rawValue: String) {
        permission("permission"), question("question"), plan("plan"), review("review"), auth("auth"),
        rateLimit("rate_limit"), quota("quota"), checks("checks"), conflict("conflict"), stalled("stalled"),
        offline("offline"), error("error"), budget("budget"),
        timeout("timeout"), refused("refused"), starting("starting"), background("background"),
        interrupted("interrupted"), scheduled("scheduled"), paused("paused"),
        user("user"), superseded("superseded"), expired("expired"), skipped("skipped"),
        `external`("external"), snoozed("snoozed"), delegated("delegated");

        /** The states a reason is valid with (table 3.2). */
        val validStates: Set<State>
            get() = when (this) {
                permission, question, plan -> setOf(State.needsInput)
                review -> setOf(State.needsInput, State.waiting)
                auth -> setOf(State.needsInput, State.blocked, State.failed)
                rateLimit, quota, checks, budget -> setOf(State.blocked, State.failed)
                error -> setOf(State.blocked, State.failed, State.waiting)
                conflict, stalled, offline -> setOf(State.blocked)
                timeout -> setOf(State.failed, State.cancelled)
                refused -> setOf(State.failed)
                starting -> setOf(State.queued, State.running)
                background, delegated -> setOf(State.running)
                interrupted -> setOf(State.waiting)
                scheduled -> setOf(State.idle, State.queued)
                paused, `external`, snoozed -> setOf(State.idle)
                user, superseded, expired -> setOf(State.cancelled)
                skipped -> setOf(State.done)
            }

        /** Valid with [state], or with an extended state whose fallback [state] is (3.2, last rules). */
        fun isValid(state: State): Boolean = validStates.any { it == state || State.fallback[it] == state }

        companion object {
            val allCases: List<Reason> get() = entries
            private val byRaw = entries.associateBy { it.rawValue }
            private val extension = Regex("^x-[a-z0-9]+(-[a-z0-9_]+)+$")

            fun fromRawValue(raw: String): Reason? = byRaw[raw]

            /** `x-<tool>-<name>`: valid with any state, never known. */
            fun isExtension(s: String): Boolean = extension.containsMatchIn(s)
        }
    }

    /** The item another source reports for the same work (3.5). */
    data class SameAs(val source: String, val id: String)

    /** Another item this one points at, by identity ([origin] optional). Carried, never followed. */
    data class Ref(val origin: String? = null, val source: String, val id: String)

    data class Link(val label: String, val url: String)

    /** A pinned item's place among the pinned ones, lowest first; those with a null [index] come after. */
    data class Pin(val index: Int? = null)

    /** The item sorts above every unpinned item under every sort, and no filter or trimming hides it. */
    val pinned: Boolean get() = pin != null

    /** On the wire it is `pinned`'s value, in place of `true`. */
    val pinIndex: Int? get() = pin?.index

    /** Unpinning drops the index; pinning keeps one already there. */
    fun withPinned(pinned: Boolean): ActivityItem = copy(pin = if (pinned) pin ?: Pin() else null)

    /** An index pins the item; null removes the index and leaves it as pinned as it was. */
    fun withPinIndex(index: Int?): ActivityItem = copy(pin = if (index != null) Pin(index) else pin?.copy(index = null))

    /**
     * The reason when it is in table 3.2 and valid with the state (or with the state it stands in
     * for under 3.4). Null for no reason, an unknown one, an extension, or a mismatch.
     */
    val knownReason: Reason? get() = reason?.let(Reason::fromRawValue)?.takeIf { it.isValid(state) }

    /**
     * The item with the state and reason set together: the reason is cleared unless given (3.2),
     * and [stateSince] moves when the state changes.
     */
    fun set(state: State, reason: String? = null, at: Instant): ActivityItem =
        copy(state = state, reason = reason, stateSince = if (state != this.state) at else stateSince)

    /** The item's identity: `origin/source/id`. */
    val key: String get() = key(origin, source, id)

    /** The kind to draw: an unknown kind is `task` (2.1). */
    val displayKind: String get() = kind?.takeIf { it in knownKinds } ?: "task"

    /**
     * The JSON form. [legacy] is `GET /v1/items` (five states, ISO times, no v1 fields);
     * [accepting] are the extended states the reader takes, null for all of them.
     */
    fun toJSON(legacy: Boolean = false, accepting: Set<State>? = null): JSONValue.object_ {
        val o = LinkedHashMap<String, JSONValue>()
        fun put(k: String, v: String?) { if (v != null) o[k] = JSONValue.string(v) }
        fun put(k: String, v: Double?) { if (v != null) o[k] = JSONValue.number(v) }
        fun put(k: String, v: List<String>?) { if (v != null) o[k] = JSONValue.array(v.map(JSONValue::string)) }
        fun put(k: String, v: Instant?) {
            if (v == null) return
            o[k] = if (legacy) JSONValue.string(VisorJSON.iso8601(v)) else JSONValue.number(v.timeIntervalSince1970)
        }
        put("id", id)
        put("source", source)
        if (origin.isNotEmpty()) put("origin", origin)
        put("via", via)
        put("kind", kind)
        put("tool", tool)
        put("platform", platform)
        put("parent", parent)
        put("parent_source", parentSource)
        put("parent_origin", parentOrigin)
        put("title", title)
        put("detail", detail)
        put("summary", summary)
        put("ask", ask)
        put("project", project)
        put("people", people)
        put("state", (if (legacy) state.legacy else if (accepting != null) state.downgraded(accepting) else state).rawValue)
        if (!legacy) {
            put("reason", reason)
            sameAs?.let { o["same_as"] = JSONValue.object_(mapOf("source" to JSONValue.string(it.source), "id" to JSONValue.string(it.id))) }
        }
        put("state_since", stateSince)
        put("progress", progress)
        put("url", url)
        put("web_url", webURL)
        links?.let { l ->
            o["links"] = JSONValue.array(l.map { JSONValue.object_(mapOf("label" to JSONValue.string(it.label), "url" to JSONValue.string(it.url))) })
        }
        put("color", color)
        icon?.let { o["icon"] = it.toJSON(legacy) }
        put("model", model)
        put("cwd", cwd)
        put("branch", branch)
        put("started_at", startedAt)
        put("updated_at", updatedAt)
        put("ended_at", endedAt)
        put("ttl", ttl)
        if (unread && !legacy) o["unread"] = JSONValue.bool(true)
        put("resume_at", resumeAt)
        children?.let { c -> o["children"] = JSONValue.object_(c.mapValues { JSONValue.number(it.value.toDouble()) }) }
        if (isPrivate) o["private"] = JSONValue.bool(true)
        if (!legacy) {
            pin?.let { p -> o["pinned"] = p.index?.let { JSONValue.number(it.toDouble()) } ?: JSONValue.bool(true) }
            refs?.let { l ->
                o["refs"] = JSONValue.array(l.map { r ->
                    JSONValue.object_(buildMap {
                        r.origin?.let { put("origin", JSONValue.string(it)) }
                        put("source", JSONValue.string(r.source))
                        put("id", JSONValue.string(r.id))
                    })
                })
            }
        }
        meta?.let { o["meta"] = JSONValue.object_(it) }
        return JSONValue.object_(o)
    }

    companion object {
        const val maxRefs = 100
        val knownKinds: Set<String> = setOf(
            "conversation", "session", "subagent", "delegation", "job", "process", "pr", "issue", "run", "alert", "task",
        )

        fun key(origin: String, source: String, id: String): String = "$origin/$source/$id"

        /**
         * Reads one item leniently: only a missing, empty or mistyped `id` and a missing `title`
         * throw [VisorJSON.DecodeError]. Any other field that can't be read is as if absent.
         */
        fun fromJSON(v: JSONValue): ActivityItem {
            val o = (v as? JSONValue.object_)?.value ?: throw VisorJSON.DecodeError("not an object")
            fun str(k: String, limit: Int? = null): String? =
                o[k]?.stringValue?.let { if (limit != null) clip(it, limit) else it }
            fun strings(k: String): List<String>? {
                val a = (o[k] as? JSONValue.array)?.value ?: return null
                return a.map { it.stringValue ?: return null }
            }
            fun date(k: String): Instant? = VisorJSON.date(o[k])
            fun bool(k: String): Boolean = (o[k] as? JSONValue.bool)?.value == true

            val rawID = str("id") ?: throw VisorJSON.DecodeError("id must be a string")
            if (rawID.isEmpty()) throw VisorJSON.DecodeError("id must not be empty")
            val title = str("title", 200) ?: throw VisorJSON.DecodeError("title must be a string")
            val pinNumber = o["pinned"]?.numberValue?.takeIf { it >= 0 && it == Math.rint(it) && it < 9.2e18 }
            return ActivityItem(
                id = clip(rawID, 200),
                title = title,
                source = str("source") ?: "",
                origin = str("origin") ?: "",
                via = strings("via"),
                kind = str("kind"), tool = str("tool"), platform = str("platform"),
                parent = str("parent"), parentSource = str("parent_source"), parentOrigin = str("parent_origin"),
                detail = str("detail", 500),
                summary = strings("summary")?.take(2)?.map { clip(it, 200) },
                ask = str("ask", 500),
                project = str("project"),
                people = strings("people"),
                state = str("state")?.let(State::parsing) ?: State.running,
                reason = str("reason", 64),
                sameAs = (o["same_as"] as? JSONValue.object_)?.value?.let { s ->
                    val src = s["source"]?.stringValue
                    val id = s["id"]?.stringValue
                    if (src.isNullOrEmpty() || id.isNullOrEmpty()) null else SameAs(src, id)
                },
                stateSince = date("state_since"),
                progress = o["progress"]?.numberValue?.coerceIn(0.0, 1.0),
                url = str("url"), webURL = str("web_url"),
                links = validLinks(o["links"])?.take(8),
                color = str("color"), icon = o["icon"]?.let(ActivityIcon::fromJSON), model = str("model"),
                cwd = str("cwd"), branch = str("branch"),
                startedAt = date("started_at"),
                updatedAt = date("updated_at") ?: currentDate(),
                endedAt = date("ended_at"),
                ttl = o["ttl"]?.numberValue,
                unread = bool("unread"),
                resumeAt = date("resume_at"),
                children = validChildren(o["children"]),
                isPrivate = bool("private"),
                pin = if (pinNumber != null) Pin(pinNumber.toInt()) else if (bool("pinned")) Pin() else null,
                refs = validRefs(o["refs"]),
                // Over 4 KB serialized: dropped rather than cut, since a cut object means nothing.
                meta = (o["meta"] as? JSONValue.object_)?.takeIf { it.encoded().size <= 4096 }?.value,
            )
        }

        /** One malformed link loses the list, as in Swift. */
        private fun validLinks(raw: JSONValue?): List<Link>? {
            val a = (raw as? JSONValue.array)?.value ?: return null
            return a.map { v ->
                val l = (v as? JSONValue.object_)?.value ?: return null
                Link(l["label"]?.stringValue ?: return null, l["url"]?.stringValue ?: return null)
            }
        }

        /**
         * `refs` as received: entries that are objects with non-empty string `source` and `id`, and
         * `origin` when it is a non-empty string; other fields are not kept. The first [maxRefs]
         * valid entries; null when none is valid.
         */
        internal fun validRefs(raw: JSONValue?): List<Ref>? {
            val a = (raw as? JSONValue.array)?.value ?: return null
            return a.asSequence().mapNotNull { v ->
                val o = (v as? JSONValue.object_)?.value
                val src = o?.get("source")?.stringValue
                val id = o?.get("id")?.stringValue
                if (src.isNullOrEmpty() || id.isNullOrEmpty()) null
                else Ref(o["origin"]?.stringValue?.takeIf { it.isNotEmpty() }, src, id)
            }.take(maxRefs).toList().ifEmpty { null }
        }

        internal fun clip(s: String, n: Int): String = prefixGraphemes(s, n)

        /**
         * `children` as received, keeping entries whose key is a state name and whose value is a
         * non-negative integer. Null when nothing is left.
         */
        internal fun validChildren(raw: JSONValue?): Map<String, Int>? {
            val o = (raw as? JSONValue.object_)?.value ?: return null
            val out = LinkedHashMap<String, Int>()
            for ((k, v) in o) {
                val n = v.numberValue ?: continue
                if (State.fromRawValue(k) != null && n >= 0 && n == Math.rint(n) && n <= Int.MAX_VALUE) out[k] = n.toInt()
            }
            return out.ifEmpty { null }
        }
    }
}

/**
 * An icon: an https, file or data URL, or a relative reference (5.8).
 *
 * In JSON it is a string, or `{"url": ..., "template": true|false, "color": "#hex"}`. A string, or
 * an object without `template`, is inferred: an SVG is a template, anything else a real image.
 * A template draws as a mask, tinted by [tint]; a real image draws as it is, with app-icon corners
 * when it is a raster image.
 */
data class ActivityIcon(
    val url: String,
    /** null: inferred from the URL. */
    val template: Boolean? = null,
    /** The tint of a template icon, as hex. */
    val color: String? = null,
) {
    /**
     * Whether the URL alone says template or real. null when the URL can't tell; the renderer then
     * sniffs the bytes, as before v1.
     */
    val templateFromURL: Boolean?
        get() {
            if (template != null) return template
            val l = url.lowercase()
            if (l.startsWith("data:")) return if (l.startsWith("data:image/svg")) true else if (l.startsWith("data:image/")) false else null
            val path = l.split("?").firstOrNull { it.isNotEmpty() } ?: l
            val ext = path.trimEnd('/').substringAfterLast('/').substringAfterLast('.', "")
            return if (ext == "svg") true else if (ext in raster) false else null
        }

    /** Template or real, given whether the image's bytes turned out to be SVG. */
    fun isTemplate(sniffedSVG: Boolean): Boolean = templateFromURL ?: sniffedSVG

    /**
     * Where a template icon's tint comes from, in order: the icon's `color`, the item's `color`,
     * the state's color when the item is active or needs a person, else the row's text color.
     */
    sealed interface Tint {
        data class hex(val value: String) : Tint
        data class state(val value: ActivityItem.State) : Tint
        data object text : Tint
    }

    fun tint(item: ActivityItem?): Tint {
        if (color != null && HexColor(color) != null) return Tint.hex(color)
        val c = item?.color
        if (c != null && HexColor(c) != null) return Tint.hex(c)
        val s = item?.state
        return if (s != null && s.isActive) Tint.state(s) else Tint.text
    }

    /** The same icon with its URL resolved against a base (5.8). */
    fun resolved(base: HttpUrl?): ActivityIcon {
        if (base == null || url.isEmpty() || "://" in url || url.startsWith("data:")) return this
        return copy(url = (base.resolve(url) ?: return this).toString())
    }

    /** The string form when nothing beyond the URL is set, or in legacy output (`GET /v1/items`). */
    fun toJSON(legacy: Boolean = false): JSONValue {
        if (legacy || (template == null && color == null)) return JSONValue.string(url)
        return JSONValue.object_(buildMap {
            put("url", JSONValue.string(url))
            template?.let { put("template", JSONValue.bool(it)) }
            color?.let { put("color", JSONValue.string(it)) }
        })
    }

    companion object {
        private val raster = setOf("png", "jpg", "jpeg", "gif", "webp", "heic", "tif", "tiff", "icns", "bmp", "pdf")

        /** Null when it is neither a string nor an object with a string `url`. */
        fun fromJSON(v: JSONValue): ActivityIcon? {
            v.stringValue?.let { return ActivityIcon(it) }
            val o = (v as? JSONValue.object_)?.value ?: return null
            return ActivityIcon(o["url"]?.stringValue ?: return null, (o["template"] as? JSONValue.bool)?.value, o["color"]?.stringValue)
        }
    }
}

/** Any JSON value, for `meta` and other producer-specific data, and what every type here is read from. */
sealed interface JSONValue {
    data object null_ : JSONValue
    data class bool(val value: Boolean) : JSONValue
    data class number(val value: Double) : JSONValue
    data class string(val value: String) : JSONValue
    data class array(val value: List<JSONValue>) : JSONValue
    data class object_(val value: Map<String, JSONValue>) : JSONValue

    val stringValue: String? get() = (this as? string)?.value
    val numberValue: Double? get() = (this as? number)?.value

    operator fun get(key: String): JSONValue? = (this as? object_)?.value?.get(key)

    /** Serialized with sorted keys. `/` is written `\/` unless [escapeSlashes] is off, as Foundation does. */
    fun encoded(escapeSlashes: Boolean = true): ByteArray = encodedString(escapeSlashes).toByteArray()

    fun encodedString(escapeSlashes: Boolean = true): String = StringBuilder().also { write(it, escapeSlashes) }.toString()

    private fun write(b: StringBuilder, slashes: Boolean) {
        when (this) {
            null_ -> b.append("null")
            is bool -> b.append(value)
            is number -> b.append(literal(value))
            is string -> quote(value, b, slashes)
            is array -> {
                b.append('[')
                value.forEachIndexed { i, v -> if (i > 0) b.append(','); v.write(b, slashes) }
                b.append(']')
            }
            is object_ -> {
                b.append('{')
                value.keys.sorted().forEachIndexed { i, k ->
                    if (i > 0) b.append(',')
                    quote(k, b, slashes)
                    b.append(':')
                    value.getValue(k).write(b, slashes)
                }
                b.append('}')
            }
        }
    }

    companion object {
        private val numberForm = Regex("-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][+-]?[0-9]+)?")
        private const val maxDepth = 512

        /** Strict JSON in UTF-8. Null when it isn't. */
        fun parse(data: ByteArray): JSONValue? {
            val text = try {
                Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                    .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(data)).toString()
            } catch (_: java.nio.charset.CharacterCodingException) {
                return null
            }
            return parse(text.removePrefix("\uFEFF"))
        }

        fun parse(text: String): JSONValue? = try {
            from(Json.parseToJsonElement(text), 0)
        } catch (_: IllegalArgumentException) { // SerializationException is one
            null
        }

        /** kotlinx lets any bare word through as a literal, so those are checked here. */
        private fun from(e: JsonElement, depth: Int): JSONValue {
            require(depth <= maxDepth) { "nested too deeply" }
            return when (e) {
                JsonNull -> null_
                is JsonPrimitive -> when {
                    e.isString -> string(e.content)
                    e.content == "true" -> bool(true)
                    e.content == "false" -> bool(false)
                    else -> {
                        require(numberForm.matches(e.content)) { "not a JSON literal" }
                        number(e.content.toDouble().also { require(it.isFinite()) { "number out of range" } })
                    }
                }
                is JsonArray -> array(e.map { from(it, depth + 1) })
                is JsonObject -> object_(e.mapValues { from(it.value, depth + 1) })
            }
        }

        private fun literal(d: Double): String {
            if (d == Math.rint(d) && Math.abs(d) < 1e15) return d.toLong().toString()
            // Java writes 1.79648841328E9 from 10^7 up.
            return if (Math.abs(d) in 1e-5..1e16) BigDecimal(d.toString()).toPlainString() else d.toString()
        }

        private fun quote(s: String, b: StringBuilder, slashes: Boolean) {
            b.append('"')
            for (c in s) when {
                c == '"' -> b.append("\\\"")
                c == '\\' -> b.append("\\\\")
                c == '/' && slashes -> b.append("\\/")
                c == '\n' -> b.append("\\n")
                c == '\r' -> b.append("\\r")
                c == '\t' -> b.append("\\t")
                c == '\b' -> b.append("\\b")
                c == '\u000C' -> b.append("\\f")
                c < ' ' -> b.append("\\u%04x".format(c.code))
                else -> b.append(c)
            }
            b.append('"')
        }
    }
}

/** Project and person details, sent once rather than on every item (2.3). */
data class ActivityDirectory(val projects: Map<String, Project> = emptyMap(), val people: Map<String, Person> = emptyMap()) {
    data class Project(
        val title: String? = null,
        /** The app icon. Inferred like an item's icon when given as a string. */
        val icon: ActivityIcon? = null,
        /** A line symbol, used when [icon] is absent. Always drawn as a template. */
        val symbol: ActivityIcon? = null,
        val color: String? = null,
        val url: String? = null,
    ) {
        fun toJSON(): JSONValue = JSONValue.object_(buildMap {
            title?.let { put("title", JSONValue.string(it)) }
            icon?.let { put("icon", it.toJSON()) }
            symbol?.let { put("symbol", it.toJSON()) }
            color?.let { put("color", JSONValue.string(it)) }
            url?.let { put("url", JSONValue.string(it)) }
        })
    }

    data class Person(val name: String? = null, val avatar: ActivityIcon? = null, val agent: Boolean? = null) {
        fun toJSON(): JSONValue = JSONValue.object_(buildMap {
            name?.let { put("name", JSONValue.string(it)) }
            avatar?.let { put("avatar", it.toJSON()) }
            agent?.let { put("agent", JSONValue.bool(it)) }
        })
    }

    val isEmpty: Boolean get() = projects.isEmpty() && people.isEmpty()

    /** A directory event or pushed directory: entries replace, `null` deletes (5.4). */
    data class Patch(val projects: Map<String, Project?>? = null, val people: Map<String, Person?>? = null) {
        companion object {
            /** Null when any entry can't be read: a patch applies whole or not at all. */
            fun fromJSON(v: JSONValue): Patch? = try {
                if (v !is JSONValue.object_) null
                else Patch(entries(v["projects"], ::project), entries(v["people"], ::person))
            } catch (_: Mistyped) {
                null
            }
        }
    }

    fun merge(p: Patch): ActivityDirectory = ActivityDirectory(patched(projects, p.projects), patched(people, p.people))

    /** Entries of [d] win. */
    fun merge(d: ActivityDirectory): ActivityDirectory = ActivityDirectory(projects + d.projects, people + d.people)

    fun toJSON(): JSONValue = JSONValue.object_(mapOf(
        "projects" to JSONValue.object_(projects.mapValues { it.value.toJSON() }),
        "people" to JSONValue.object_(people.mapValues { it.value.toJSON() }),
    ))

    private class Mistyped : Exception()

    companion object {
        /** Null when it isn't an object. A map with an entry that can't be read is empty. */
        fun fromJSON(v: JSONValue): ActivityDirectory? {
            if (v !is JSONValue.object_) return null
            fun <T : Any> read(k: String, f: (JSONValue) -> T): Map<String, T> = try {
                present(entries(v[k], f) ?: emptyMap())
            } catch (_: Mistyped) {
                emptyMap()
            }
            return ActivityDirectory(read("projects", ::project), read("people", ::person))
        }

        private fun <T : Any> present(m: Map<String, T?>): Map<String, T> {
            val out = LinkedHashMap<String, T>()
            for ((k, x) in m) if (x != null) out[k] = x
            return out
        }

        private fun <T : Any> patched(old: Map<String, T>, p: Map<String, T?>?): Map<String, T> =
            if (p == null) old else present(old + p)

        private fun <T : Any> entries(v: JSONValue?, f: (JSONValue) -> T): Map<String, T?>? = when (v) {
            null, JSONValue.null_ -> null
            is JSONValue.object_ -> v.value.mapValues { if (it.value == JSONValue.null_) null else f(it.value) }
            else -> throw Mistyped()
        }

        private fun string(v: JSONValue?): String? =
            if (v == null || v == JSONValue.null_) null else v.stringValue ?: throw Mistyped()
        private fun icon(v: JSONValue?): ActivityIcon? =
            if (v == null || v == JSONValue.null_) null else ActivityIcon.fromJSON(v) ?: throw Mistyped()

        private fun project(v: JSONValue): Project {
            if (v !is JSONValue.object_) throw Mistyped()
            return Project(string(v["title"]), icon(v["icon"]), icon(v["symbol"]), string(v["color"]), string(v["url"]))
        }

        private fun person(v: JSONValue): Person {
            if (v !is JSONValue.object_) throw Mistyped()
            val agent = when (val a = v["agent"]) {
                null, JSONValue.null_ -> null
                is JSONValue.bool -> a.value
                else -> throw Mistyped()
            }
            return Person(string(v["name"]), icon(v["avatar"]), agent)
        }
    }
}

object VisorJSON {
    /** [tooLarge] is true when an item is over the 16 KB limit (push answers 413). */
    class DecodeError(val description: String, val tooLarge: Boolean = false) : Exception(description)

    /** What `encode` writes: see [ActivityItem.toJSON]. */
    class Encoder internal constructor(private val legacy: Boolean, private val accepting: Set<ActivityItem.State>?) {
        fun encode(item: ActivityItem): ByteArray = item.toJSON(legacy, accepting).encoded(escapeSlashes = legacy)
    }

    /** `GET /v1/items`: ISO 8601 times and the five legacy states, as before v1; no `reason` or `same_as`. */
    val encoder = Encoder(legacy = true, accepting = null)

    /** The remote protocol: epoch seconds, every state. */
    val v1Encoder = Encoder(legacy = false, accepting = null)

    /** The v1 encoder for a reader that accepts [accepting] beyond the base seven states (3.4). */
    fun v1Encoder(accepting: Set<ActivityItem.State>) = Encoder(legacy = false, accepting = accepting)

    /** ISO 8601 with a zone, fractional seconds allowed. */
    fun date(s: String): Instant? = try {
        OffsetDateTime.parse(s, DateTimeFormatter.ISO_OFFSET_DATE_TIME).toInstant()
    } catch (_: java.time.DateTimeException) {
        null
    }

    /** Times are epoch seconds (fractions allowed) or ISO 8601 with a zone. */
    internal fun date(v: JSONValue?): Instant? = v?.numberValue?.let(::instantOf) ?: v?.stringValue?.let(::date)

    internal fun iso8601(t: Instant): String = DateTimeFormatter.ISO_INSTANT.format(t.truncatedTo(ChronoUnit.SECONDS))

    /** One item, without the 16 KB limit. Throws [DecodeError]. */
    fun decodeItem(data: ByteArray): ActivityItem = ActivityItem.fromJSON(JSONValue.parse(data) ?: throw DecodeError("not JSON"))

    /** Accepts one item, an array of items, or `{"items": [...]}`. Throws [DecodeError]. */
    fun decodeItems(data: ByteArray): List<ActivityItem> = decodeBody(data).items

    data class Body(val items: List<ActivityItem>, val directory: ActivityDirectory.Patch?)

    /** Like [decodeItems], and also returns a `directory` given beside `items` in the object form. */
    fun decodeBody(data: ByteArray): Body = decodeBody(JSONValue.parse(data) ?: throw DecodeError("not JSON"))

    fun decodeBody(any: JSONValue): Body {
        val items = any["items"]
        var directory: ActivityDirectory.Patch? = null
        val raw = when {
            any is JSONValue.array -> any.value
            items is JSONValue.array -> {
                directory = any["directory"]?.let(ActivityDirectory.Patch::fromJSON)
                items.value
            }
            any["id"] != null -> listOf(any)
            else -> throw DecodeError("expected an item, an array of items, or {\"items\": [...]}")
        }
        return Body(raw.mapIndexed { i, r ->
            if (r !is JSONValue.object_) throw DecodeError("item $i is not an object")
            if (r.encoded().size > 16 * 1024) throw DecodeError("item $i is over 16 KB", tooLarge = true)
            try {
                ActivityItem.fromJSON(r)
            } catch (e: DecodeError) {
                throw DecodeError("item $i: ${e.description}")
            }
        }, directory)
    }
}

/**
 * The origin id of protocol 5.2: the first label of the host name, lowercased, with characters
 * outside `[a-z0-9_-]` replaced by `-`.
 */
object OriginID {
    fun sanitize(name: String): String {
        val first = name.split(".").firstOrNull { it.isNotEmpty() } ?: name
        val s = graphemes(first.lowercase()).joinToString("") { g ->
            val c = g.singleOrNull()
            if (c != null && (c in 'a'..'z' || c in '0'..'9' || c == '_' || c == '-')) g else "-"
        }.trimStart('_', '-')
        return s.ifEmpty { "localhost" }.take(63)
    }

    /**
     * `$HOSTNAME`, else `localhost`. The JVM has no `gethostname` that is sure not to go to DNS, so
     * an app gives its store an origin of its own.
     */
    val hostName: String get() = System.getenv("HOSTNAME")?.takeIf { it.isNotEmpty() } ?: "localhost"

    /** The default origin id for this machine. */
    val system: String get() = sanitize(hostName)
}

/**
 * A color written as hex: `#RGB`, `#RRGGBB` or `#RRGGBBAA`, with or without the `#`.
 * Components are 0...1. `HexColor("#f80")` reads one, null when it can't.
 */
data class HexColor(val red: Double, val green: Double, val blue: Double, val alpha: Double = 1.0) {
    companion object {
        operator fun invoke(text: String): HexColor? {
            var hex = text.trimWhitespaces().removePrefix("#")
            if (!hex.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }) return null
            if (hex.length == 3) hex = hex.map { "$it$it" }.joinToString("")
            if (hex.length == 6) hex += "ff"
            if (hex.length != 8) return null
            val n = hex.toLong(16)
            fun byte(shift: Int) = ((n shr shift) and 0xff) / 255.0
            return HexColor(byte(24), byte(16), byte(8), byte(0))
        }
    }
}
