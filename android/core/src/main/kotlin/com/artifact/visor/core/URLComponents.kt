package com.artifact.visor.core

import java.io.ByteArrayOutputStream
import java.net.IDN

/** `URLQueryItem`: a decoded name, and a value that is null when the item had no `=`. */
internal data class URLQueryItem(val name: String, val value: String?)

/**
 * The parts of Foundation's `URLComponents` the ported files use, reading strings as Foundation
 * does: characters a URL can't hold are percent-encoded, and a scheme, host or port that can't be
 * read makes the whole string unreadable. The `percentEncoded` fields hold what is written; the
 * others are decoded.
 */
internal data class URLComponents(
    val scheme: String? = null,
    val percentEncodedUser: String? = null,
    val percentEncodedPassword: String? = null,
    val percentEncodedHost: String? = null,
    val port: Long? = null,
    val percentEncodedPath: String = "",
    val percentEncodedQuery: String? = null,
    val percentEncodedFragment: String? = null,
) {
    val user: String? get() = percentEncodedUser?.let(::decode)
    val password: String? get() = percentEncodedPassword?.let(::decode)
    val host: String? get() = percentEncodedHost?.let { h -> decode(if (h.contains("xn--", ignoreCase = true)) IDN.toUnicode(h) else h) }
    val path: String get() = decode(percentEncodedPath)

    val queryItems: List<URLQueryItem>?
        get() = percentEncodedQuery?.let { q ->
            if (q.isEmpty()) return emptyList()
            q.split("&").map { p ->
                val i = p.indexOf('=')
                if (i < 0) URLQueryItem(decode(p), null) else URLQueryItem(decode(p.substring(0, i)), decode(p.substring(i + 1)))
            }
        }

    fun withQueryItems(items: List<URLQueryItem>?): URLComponents = copy(percentEncodedQuery = items?.joinToString("&") {
        encode(it.name, QUERY_ITEM) + (it.value?.let { v -> "=" + encode(v, QUERY_ITEM) } ?: "")
    })

    val string: String
        get() = buildString {
            scheme?.let { append(it).append(':') }
            if (percentEncodedHost != null) {
                append("//")
                if (percentEncodedUser != null || percentEncodedPassword != null) {
                    append(percentEncodedUser ?: "")
                    percentEncodedPassword?.let { append(':').append(it) }
                    append('@')
                }
                append(percentEncodedHost)
                port?.let { append(':').append(it) }
            }
            append(percentEncodedPath)
            percentEncodedQuery?.let { append('?').append(it) }
            percentEncodedFragment?.let { append('#').append(it) }
        }

    companion object {
        private const val UNRESERVED = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        private const val SUB_DELIMS = "!$&'()*+,;="
        private const val USER = UNRESERVED + SUB_DELIMS
        private const val PATH = UNRESERVED + SUB_DELIMS + ":@/"
        private const val QUERY = PATH + "?"
        private val QUERY_ITEM = QUERY.filter { it != '&' && it != '=' }

        private val schemeForm = Regex("[A-Za-z][A-Za-z0-9+.-]*")
        private val ipLiteral = Regex("\\[[0-9A-Fa-f:.vV%A-Za-z_~-]+]")

        /** Null when [string] isn't a URL Foundation reads. */
        operator fun invoke(string: String): URLComponents? {
            var rest = string
            val fragment = rest.indexOf('#').takeIf { it >= 0 }?.let { i -> rest.substring(i + 1).also { rest = rest.substring(0, i) } }
            val query = rest.indexOf('?').takeIf { it >= 0 }?.let { i -> rest.substring(i + 1).also { rest = rest.substring(0, i) } }
            var scheme: String? = null
            val colon = rest.indexOf(':')
            val slash = rest.indexOf('/')
            if (colon >= 0 && (slash < 0 || colon < slash)) {
                scheme = rest.substring(0, colon)
                if (!schemeForm.matches(scheme)) return null
                rest = rest.substring(colon + 1)
            }
            var user: String? = null
            var password: String? = null
            var host: String? = null
            var port: Long? = null
            if (rest.startsWith("//")) {
                val end = rest.indexOf('/', 2).let { if (it < 0) rest.length else it }
                var authority = rest.substring(2, end)
                rest = rest.substring(end)
                val at = authority.lastIndexOf('@')
                if (at >= 0) {
                    val info = authority.substring(0, at)
                    authority = authority.substring(at + 1)
                    val c = info.indexOf(':')
                    user = fix(if (c < 0) info else info.substring(0, c), USER)
                    if (c >= 0) password = fix(info.substring(c + 1), USER)
                }
                val portAt = authority.indexOf(':', maxOf(authority.lastIndexOf(']'), 0))
                if (portAt >= 0) {
                    val digits = authority.substring(portAt + 1)
                    if (digits.isNotEmpty()) port = digits.takeIf { d -> d.all { it in '0'..'9' } }?.toLongOrNull() ?: return null
                    authority = authority.substring(0, portAt)
                }
                host = readHost(authority) ?: return null
            }
            return URLComponents(
                scheme, user, password, host, port, fix(rest, PATH), query?.let { fix(it, QUERY) }, fragment?.let { fix(it, QUERY) },
            )
        }

        private fun readHost(h: String): String? {
            if (h.startsWith("[")) return h.takeIf(ipLiteral::matches)
            if (h.all { it in USER } || (h.all { it in USER || it == '%' } && fix(h, USER) == h)) return h
            if (h.any { it.code < 0x80 && it !in USER }) return null
            return try {
                IDN.toASCII(h)
            } catch (_: IllegalArgumentException) {
                null
            }
        }

        /** Encodes what [allowed] lacks, leaving percent-escapes already there. */
        private fun fix(s: String, allowed: String): String = write(s, allowed, keepEscapes = true)

        fun encode(s: String, allowed: String = QUERY_ITEM): String = write(s, allowed, keepEscapes = false)

        private fun write(s: String, allowed: String, keepEscapes: Boolean): String {
            if (s.all { it in allowed }) return s
            val bytes = s.toByteArray()
            return buildString {
                bytes.forEachIndexed { i, b ->
                    val c = (b.toInt() and 0xff).toChar()
                    val escape = keepEscapes && c == '%' && i + 2 < bytes.size && hex(bytes[i + 1]) >= 0 && hex(bytes[i + 2]) >= 0
                    if (c in allowed || escape) append(c) else append('%').append("%02X".format(b.toInt() and 0xff))
                }
            }
        }

        fun decode(s: String): String {
            if ('%' !in s) return s
            val bytes = s.toByteArray()
            val out = ByteArrayOutputStream(bytes.size)
            var i = 0
            while (i < bytes.size) {
                val hi = if (bytes[i] == '%'.code.toByte() && i + 2 < bytes.size) hex(bytes[i + 1]) else -1
                val lo = if (hi >= 0) hex(bytes[i + 2]) else -1
                if (lo >= 0) {
                    out.write(hi * 16 + lo)
                    i += 3
                } else {
                    out.write(bytes[i].toInt())
                    i += 1
                }
            }
            return out.toString(Charsets.UTF_8)
        }

        private fun hex(b: Byte): Int = b.toInt().toChar().let { if (it.code < 0x80) Character.digit(it, 16) else -1 }
    }
}
