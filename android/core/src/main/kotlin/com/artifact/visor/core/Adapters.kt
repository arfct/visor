package com.artifact.visor.core

/**
 * Turns a source's response body into activity items.
 * To support a new format, add a type here and list it in [ActivityAdapters.all].
 */
interface ActivityAdapter {
    val format: String

    /** Throws [VisorJSON.DecodeError] when the body isn't in this format. */
    fun items(from: ByteArray): List<ActivityItem>
}

object ActivityAdapters {
    val all: Map<String, ActivityAdapter> = listOf(VisorAdapter, MultiplexerAdapter).associateBy { it.format }

    fun named(format: String): ActivityAdapter? = all[format]

    data class Result(val items: List<ActivityItem>, val format: String)

    /**
     * Reads the body with whichever format parses it, trying [preferred] first, then the board's
     * format (it needs a `hosts` list, so it can't misread Visor's own), then Visor's. Returns the
     * format that worked; throws the first format's error when none does.
     */
    fun items(from: ByteArray, preferred: String? = null): Result {
        val order = (listOfNotNull(preferred?.let(all::get)) + MultiplexerAdapter + VisorAdapter).distinct()
        var first: VisorJSON.DecodeError? = null
        for (a in order) {
            try {
                return Result(a.items(from), a.format)
            } catch (e: VisorJSON.DecodeError) {
                if (first == null) first = e
            }
        }
        throw first!!
    }
}

/** Visor's own format: one item, an array, or `{"items": [...]}`. See README. */
object VisorAdapter : ActivityAdapter {
    override val format = "visor"
    override fun items(from: ByteArray): List<ActivityItem> = VisorJSON.decodeItems(from)
}

/** The multiplexer board's `GET /api/fleet` (arfct/multiplexer, schema 1). */
object MultiplexerAdapter : ActivityAdapter {
    override val format = "multiplexer"

    /** An object read strictly: a field of the wrong type throws, a missing or null one is null. */
    private class Fields(v: JSONValue, private val what: String) {
        private val o = (v as? JSONValue.object_)?.value ?: throw VisorJSON.DecodeError("$what is not an object")

        inline fun <reified T : JSONValue> read(key: String): T? = when (val v = o[key]) {
            null, JSONValue.null_ -> null
            is T -> v
            else -> throw VisorJSON.DecodeError("$what: $key has the wrong type")
        }
        fun string(key: String): String? = read<JSONValue.string>(key)?.value
        fun required(key: String): String = string(key) ?: throw missing(key)
        fun array(key: String): List<JSONValue>? = read<JSONValue.array>(key)?.value
        fun missing(key: String) = VisorJSON.DecodeError("$what: $key is missing")
    }

    private class Project(val icon: String?, val symbol: String?)
    private class Agent(f: Fields) {
        val id = f.required("id")
        val kind = f.string("kind")
        val state = f.string("state")
        val title = f.string("title")
        val detail = f.string("detail")
        val project = f.string("project")
        val platform = f.string("platform")
        val link = f.string("link")
        val appLink = f.string("app_link")

        /** Set when the board points `link` at a wrap post; the conversation's own thread. */
        val threadLink = f.string("thread_link")
        val lastActivity = f.read<JSONValue.number>("last_activity")?.value
    }

    override fun items(from: ByteArray): List<ActivityItem> {
        val fleet = Fields(JSONValue.parse(from) ?: throw VisorJSON.DecodeError("not JSON"), "fleet")
        val projects = fleet.read<JSONValue.object_>("projects")?.value?.mapValues {
            // Paths on the board: the app's icon (`icon/<repo>`) and the project's line-drawn symbol.
            val f = Fields(it.value, "project")
            Project(f.string("icon"), f.string("symbol"))
        } ?: emptyMap()
        val hosts = (fleet.array("hosts") ?: throw fleet.missing("hosts")).map { h ->
            val f = Fields(h, "host")
            val agents = f.read<JSONValue.object_>("snapshot")?.let { s ->
                Fields(s, "snapshot").array("agents")?.map { Agent(Fields(it, "agent")) }
            }
            Triple(f.required("name"), f.read<JSONValue.bool>("ok")?.value, agents ?: emptyList())
        }
        val out = ArrayList<ActivityItem>()
        for ((name, ok, agents) in hosts) {
            if (ok == false) continue
            for (a in agents) {
                val state = state(a.state)
                // Scheduled jobs between runs are noise; show them only while they run.
                if (a.kind == "cron" && state != ActivityItem.State.running) continue
                // An item opens its conversation in Discord or Slack, even after it was wrapped.
                val app = if (a.threadLink != null) appLink(a.threadLink) else a.appLink
                val web = a.threadLink ?: a.link
                out.add(ActivityItem(
                    id = a.id,
                    source = "",
                    title = clean(a.title) ?: a.id,
                    detail = clean(a.detail),
                    project = clean(a.project),
                    state = state,
                    url = app ?: web,
                    webURL = web,
                    icon = icon(projects[a.project ?: ""]),
                    updatedAt = a.lastActivity?.let(::instantOf) ?: currentDate(),
                    origin = OriginID.sanitize(name),
                ))
            }
        }
        return out
    }

    /** Table 3.1, with the aliases of 3.2; anything unknown is idle. */
    internal fun state(s: String?): ActivityItem.State = ActivityItem.State.parsing(s ?: "")

    /**
     * The project's app icon (real), or its line symbol (template) when it has none, as a path
     * from the board's root.
     */
    private fun icon(p: Project?): ActivityIcon? {
        fun root(path: String) = if ("://" in path || path.startsWith("/")) path else "/$path"
        clean(p?.icon)?.let { return ActivityIcon(root(it), template = false) }
        clean(p?.symbol)?.let { return ActivityIcon(root(it), template = true) }
        return null
    }

    /** The Discord app's link for a Discord web link; null for anything else. */
    internal fun appLink(web: String): String? {
        val prefix = "https://discord.com/channels/"
        return if (web.startsWith(prefix)) "discord://-/channels/" + web.removePrefix(prefix) else null
    }

    internal fun clean(s: String?): String? = s?.trimWhitespacesAndNewlines()?.ifEmpty { null }
}
