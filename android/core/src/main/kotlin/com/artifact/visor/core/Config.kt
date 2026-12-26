package com.artifact.visor.core

/**
 * A phone has no config file, so only a source's entry is here (protocol section 8). `Source` keeps
 * its Swift name.
 */
object VisorConfig {
    data class Source(
        /**
         * `poll`: Visor fetches `url` every `interval` seconds and reads it in whichever format
         * parses it, trying `format` first when it's set.
         * `activity`: Visor subscribes to the activity server at base `url` (section 5).
         */
        val id: String,
        val url: String,
        val format: String? = null,
        val interval: Double = 5.0,
        val kind: String = "poll",
        /** Extra request headers, for sources that need a key. */
        val headers: Map<String, String>? = null,
        val enabled: Boolean = true,
        /** `activity`: `all` (default) or `local`. */
        val scope: String = "all",
        /** `activity`: bearer token. */
        val token: String? = null,
        /** `paseo`: the daemon password. */
        val password: String? = null,
    ) {
        /** `url` with any password or token in it removed, for anything logged, shown or served. */
        val redactedURL: String get() = PaseoWire.redact(url)

        /** Leaves out what must not reach a log: the headers, the token and the password. */
        override fun toString() = "Source(id=$id, kind=$kind, url=$redactedURL)"

        companion object {
            fun activity(id: String, url: String, scope: String = "all", token: String? = null): Source =
                Source(id, url, kind = "activity", scope = scope, token = token)

            fun paseo(id: String, url: String, password: String? = null): Source =
                Source(id, url, kind = "paseo", password = password)
        }
    }
}
