package com.artifact.visor.core

import kotlinx.coroutines.CancellationException
import okhttp3.OkHttpClient
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Request

/**
 * `visor://` links (protocol 5.10). A web page can open one without the user asking, so a link
 * only proposes a source: the app shows it and adds nothing until the user confirms. A link
 * carries no credentials (`headers`, `token` and user info in the URL are not taken), with one
 * exception: a `kind=paseo` link may carry the daemon password, which authenticates only to the
 * host in the same URL and is shown masked in the confirmation.
 */
object AddLink {
    const val scheme = "visor"
    const val maxLinkLength = 4096
    const val maxURLLength = 2048
    const val maxNameLength = 64
    const val maxIDLength = 40

    sealed interface Action {
        /** `visor://add?url=…&name=…&kind=…` */
        data class add(val proposal: Proposal) : Action

        /** `visor://open`: open the panel. */
        data object open : Action
    }

    data class Proposal(
        /** The source to add, with an id unique among the existing sources. */
        val source: VisorConfig.Source,
        /** What the link called it, cleaned; the host when it named nothing. */
        val name: String,
        /** Index of a configured source with the same URL and kind, when there is one. */
        val existing: Int? = null,
        /** `kind=paseo`: the password, masked, for the confirmation; never the password itself. */
        val maskedPassword: String? = null,
    )

    /** Why a link was refused; [description] is for the user. */
    sealed class Failure(val description: String) : Exception(description) {
        data object notVisorLink : Failure("not a visor:// link") {
            private fun readResolve(): Any = notVisorLink
        }
        data class unknownAction(val action: String) : Failure("unknown action \"$action\"")
        data object missingURL : Failure("the link has no url") {
            private fun readResolve(): Any = missingURL
        }
        data object badURL : Failure("the url is not a valid web address") {
            private fun readResolve(): Any = badURL
        }
        data class unsupportedScheme(val scheme: String) :
            Failure("$scheme: URLs can't be added; only http and https (ws, wss or tcp for paseo)")
        data object credentialsInURL : Failure("the url carries a user name or password") {
            private fun readResolve(): Any = credentialsInURL
        }
        data object tooLong : Failure("the link is too long") {
            private fun readResolve(): Any = tooLong
        }
        data class unknownKind(val kind: String) : Failure("unknown kind \"$kind\"; use activity, poll or paseo")
    }

    private fun longer(s: String, n: Int) = s.length > n && graphemes(s).size > n

    /** Reads a link. Throws [Failure]. */
    fun parse(link: String, existing: List<VisorConfig.Source>): Action {
        if (longer(link, maxLinkLength)) throw Failure.tooLong
        val c = URLComponents.parse(link)
        if (c?.scheme?.lowercase() != scheme) throw Failure.notVisorLink
        // `visor://add?…` puts the action in the host; `visor:add?…` in the path.
        when (val action = (c.host ?: c.path).trim('/').lowercase()) {
            "open" -> return Action.open
            "add" -> {}
            else -> throw Failure.unknownAction(prefixGraphemes(action, 32))
        }
        val params = HashMap<String, String>()
        for (q in c.queryItems ?: emptyList()) params.putIfAbsent(q.name, q.value ?: "")

        val kind = (params["kind"]?.ifEmpty { null } ?: "activity").lowercase()
        if (kind != "activity" && kind != "poll" && kind != "paseo") throw Failure.unknownKind(prefixGraphemes(kind, 32))

        val raw = (params["url"] ?: "").trimWhitespacesAndNewlines()
        if (raw.isEmpty()) throw Failure.missingURL
        if (longer(raw, maxURLLength)) throw Failure.tooLong
        if (kind == "paseo") return paseo(raw, params, existing)
        val u = URLComponents.parse(raw) ?: throw Failure.badURL
        val s = u.scheme?.lowercase() ?: throw Failure.badURL
        if (s != "http" && s != "https") throw Failure.unsupportedScheme(s.take(32))
        val host = u.host
        if (host.isNullOrEmpty()) throw Failure.badURL
        if (u.user != null || u.password != null) throw Failure.credentialsInURL
        // A base URL (5.1): no trailing slash, no query or fragment.
        val url = if (kind == "activity") {
            u.copy(percentEncodedQuery = null, percentEncodedFragment = null).string.trimEnd('/')
        } else {
            raw
        }

        val name = clean(params["name"] ?: "").ifEmpty { host.lowercase() }

        val i = existing.indexOfFirst { it.kind == kind && sameURL(it.url, url) }
        if (i >= 0) return Action.add(Proposal(existing[i], name, i))
        val id = uniqueID(sourceID(name, host), existing.mapTo(HashSet()) { it.id })
        return Action.add(Proposal(if (kind == "activity") VisorConfig.Source.activity(id, url) else VisorConfig.Source(id, url), name))
    }

    /**
     * `kind=paseo`: a daemon URL in Paseo's form (`ws://host:6767/ws?password=…`, `tcp://…`) or
     * with user info (`ws://:<password>@host:6767/ws`), or a separate `password` parameter. The
     * source keeps the URL without the password and the password in its own field.
     */
    internal fun paseo(raw: String, params: Map<String, String>, existing: List<VisorConfig.Source>): Action {
        val e = try {
            PaseoWire.endpoint(raw, params["password"])
        } catch (err: PaseoWire.EndpointError) {
            throw when (err) {
                is PaseoWire.EndpointError.unsupportedScheme -> Failure.unsupportedScheme(err.scheme)
                PaseoWire.EndpointError.userName -> Failure.credentialsInURL
                PaseoWire.EndpointError.badURL -> Failure.badURL
            }
        }
        val name = clean(params["name"] ?: "").ifEmpty { e.host.lowercase() }
        val masked = e.password?.let(PaseoWire::mask)
        val i = existing.indexOfFirst { it.kind == "paseo" && sameURL(it.url, e.url) }
        if (i >= 0) return Action.add(Proposal(existing[i], name, i, masked))
        val id = uniqueID(sourceID(name, e.host), existing.mapTo(HashSet()) { it.id })
        return Action.add(Proposal(VisorConfig.Source.paseo(id, e.url, e.password), name, null, masked))
    }

    /**
     * The link with every password removed (the `password` parameter, and any password inside the
     * `url` parameter), for logs and error alerts.
     */
    fun redacted(link: String): String {
        val c = URLComponents.parse(link)
        val items = c?.queryItems ?: return PaseoWire.redact(link)
        return c.withQueryItems(items.map { q ->
            when (q.name) {
                "password", "token" -> q.copy(value = "redacted")
                "url" -> q.copy(value = q.value?.let(PaseoWire::redact))
                else -> q
            }
        }).string
    }

    /** A display name: control characters as spaces, whitespace collapsed, at most 64 characters. */
    internal fun clean(s: String): String {
        val spaced = StringBuilder()
        s.codePoints().forEach { c ->
            val t = Character.getType(c)
            val blank = t == Character.CONTROL.toInt() || t == Character.FORMAT.toInt() ||
                (c <= 0xFFFF && isWhitespaceOrNewline(c.toChar()))
            spaced.appendCodePoint(if (blank) ' '.code else c)
        }
        return prefixGraphemes(spaced.split(' ').filter { it.isNotEmpty() }.joinToString(" "), maxNameLength)
    }

    /** Lowercase `[a-z0-9._-]`, other runs as one `-`, trimmed; the host when nothing is left. */
    internal fun sourceID(name: String, host: String): String {
        fun slug(s: String): String {
            val out = StringBuilder()
            for (ch in s.lowercase()) {
                if (ch in 'a'..'z' || ch in '0'..'9' || ch == '.' || ch == '_' || ch == '-') out.append(ch)
                else if (!out.endsWith("-")) out.append('-')
            }
            return out.take(maxIDLength).trim('-', '.').toString()
        }
        return slug(name).ifEmpty { slug(host) }.ifEmpty { "source" }
    }

    internal fun uniqueID(base: String, among: Set<String>): String {
        val lower = among.mapTo(HashSet()) { it.lowercase() }
        if (base !in lower) return base
        var n = 2
        while ("$base-$n" in lower) n += 1
        return "$base-$n"
    }

    /** Same URL ignoring scheme and host case and trailing slashes. */
    fun sameURL(a: String, b: String): Boolean {
        fun norm(s: String): String {
            val t = s.trimWhitespaces().trimEnd('/')
            val c = URLComponents.parse(t) ?: return t
            return c.copy(scheme = c.scheme?.lowercase(), percentEncodedHost = c.percentEncodedHost?.lowercase()).string
        }
        return norm(a) == norm(b)
    }

    /**
     * What `<base>/.well-known/activity` says, for the confirmation; null when it doesn't answer
     * as an activity server.
     */
    data class Descriptor(val originID: String?, val name: String?)

    suspend fun describe(base: String, timeout: Double = 3.0, session: OkHttpClient = ActivitySource.defaultSession): Descriptor? = try {
        val u = "$base/.well-known/activity".toHttpUrlOrNull()
        val obj = u?.let { session.fetch(Request.Builder().url(it).build(), timeout) { r -> if (r.code == 200) JSONValue.parse(r.body!!.bytes()) else null } }
        if (obj?.get("protocol")?.stringValue != "activity") null
        else Descriptor(obj["origin"]?.get("id")?.stringValue, obj["origin"]?.get("name")?.stringValue)
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
        null
    }
}
