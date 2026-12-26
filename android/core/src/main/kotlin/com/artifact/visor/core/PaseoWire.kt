package com.artifact.visor.core

/**
 * What a phone needs of the Swift file: reading a daemon's address from an add link, and hiding
 * passwords. The daemon itself is read only on the Mac.
 */
object PaseoWire {
    const val defaultPort = 6767L

    /** Where to connect and what to authenticate with. `url` never carries the password. */
    data class Endpoint(val url: String, val password: String? = null) {
        val host: String get() = URLComponents.parse(url)?.host ?: ""
        val description: String get() = redact(url) + if (password == null) "" else " (password set)"
        override fun toString() = description
    }

    sealed class EndpointError(val description: String) : Exception(description) {
        data object badURL : EndpointError("not a Paseo daemon URL") {
            private fun readResolve(): Any = badURL
        }
        data class unsupportedScheme(val scheme: String) : EndpointError("$scheme: use ws, wss or tcp")
        data object userName : EndpointError("a user name in the URL is not used by Paseo; write ws://:<password>@host") {
            private fun readResolve(): Any = userName
        }
    }

    /**
     * Parses a Paseo daemon URL the way Paseo's clients do, plus the user-info form:
     *
     * - `ws://host:6767/ws?password=<pw>` and `wss://…`: Paseo's own form. The parameter is
     *   removed from the URL that is dialled.
     * - `tcp://host:6767?password=<pw>&ssl=true`: Paseo's connection URI, dialled as `ws://` or
     *   `wss://host:port/ws`.
     * - `ws://:<pw>@host:6767/ws`: user info, which Paseo itself rejects. A user name is refused.
     *
     * A path of `/` or none becomes `/ws`. The password in the URL wins over [password].
     */
    fun endpoint(raw: String, password: String? = null): Endpoint {
        val c = URLComponents.parse(raw.trimWhitespacesAndNewlines()) ?: throw EndpointError.badURL
        val scheme = c.scheme?.lowercase() ?: throw EndpointError.badURL
        if (c.host.isNullOrEmpty()) throw EndpointError.badURL
        var items = c.queryItems ?: emptyList()
        val fromQuery = items.firstOrNull { it.name == "password" }?.value?.ifEmpty { null }
        val ssl = items.firstOrNull { it.name == "ssl" }?.value == "true"
        items = items.filter { it.name != "password" }
        if (!c.user.isNullOrEmpty()) throw EndpointError.userName
        val fromUserInfo = c.password?.ifEmpty { null }
        var out = c.copy(percentEncodedUser = null, percentEncodedPassword = null, percentEncodedFragment = null)
        when (scheme) {
            "ws", "wss" -> {}
            "tcp" -> {
                out = out.copy(scheme = if (ssl) "wss" else "ws", port = c.port ?: defaultPort)
                items = items.filter { it.name != "ssl" }
            }
            else -> throw EndpointError.unsupportedScheme(scheme.take(16))
        }
        if (c.path.isEmpty() || c.path == "/") out = out.copy(percentEncodedPath = "/ws")
        return Endpoint(out.withQueryItems(items.ifEmpty { null }).string, fromQuery ?: fromUserInfo ?: password?.ifEmpty { null })
    }

    /**
     * The URL with any password removed: user info dropped, `password` (and `token`) query values
     * replaced. Use for every URL that is logged, shown or served.
     */
    fun redact(raw: String): String {
        val c = URLComponents.parse(raw)
        if (c?.percentEncodedHost == null) {
            // Not a URL we can take apart: hide anything after a password-looking marker.
            val i = raw.indexOf("password=", ignoreCase = true)
            return if (i < 0) raw else raw.substring(0, i + "password=".length) + "redacted"
        }
        val hadInfo = c.percentEncodedUser != null || c.percentEncodedPassword != null
        val items = c.queryItems?.map { if (it.name.lowercase() in secret) it.copy(value = "redacted") else it }
        val s = c.copy(percentEncodedUser = null, percentEncodedPassword = null).withQueryItems(items).string
        return if (hadInfo) s.replaceFirst("://", "://redacted@") else s
    }

    /** `•` for each character up to 8, for a confirmation that must not show the password. */
    fun mask(password: String): String = "•".repeat(graphemes(password).size.coerceIn(4, 8))

    private val secret = setOf("password", "token")
}
