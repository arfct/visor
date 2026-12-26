package com.artifact.visor

import okhttp3.HttpUrl
import okhttp3.Interceptor
import okhttp3.OkHttpClient
import java.io.IOException

/**
 * The app's HTTP client. Android can only allow cleartext for all hosts or for named ones, so the
 * manifest allows it and this holds it to local addresses, as `NSAllowsLocalNetworking` does.
 */
object Net {
    private val guard = Interceptor { chain ->
        val u = chain.request().url
        if (!u.isHttps && !isLocal(u.host)) throw IOException("http works only on the local network; use https")
        chain.proceed(chain.request())
    }

    /** Checked before connecting, and again for each redirect. */
    fun guarded(b: OkHttpClient.Builder): OkHttpClient.Builder = b.addInterceptor(guard).addNetworkInterceptor(guard)

    val icons: OkHttpClient by lazy { guarded(OkHttpClient.Builder()).build() }

    /** A name with no dots, a `.local` name, or a private, loopback, link-local or tailnet IP address. */
    fun isLocal(host: String): Boolean {
        val h = host.lowercase().removeSurrounding("[", "]").trimEnd('.')
        if (':' in h) {
            val first = h.substringBefore(':').toIntOrNull(16) ?: 0
            return h == "::1" || first and 0xfe00 == 0xfc00 || first and 0xffc0 == 0xfe80
        }
        val ip = ipv4(h) ?: return h.isNotEmpty() && ('.' !in h || h.endsWith(".local"))
        val (a, b) = ip
        return a == 10 || a == 127 || a == 172 && b in 16..31 || a == 192 && b == 168 || a == 169 && b == 254 || isTailnet(h)
    }

    /** 100.64.0.0/10. The VPN carries these, so they don't need the local network permission. */
    private fun isTailnet(host: String): Boolean = ipv4(host)?.let { it[0] == 100 && it[1] in 64..127 } == true

    /** Whether Android 17 asks for its local network permission before connecting to [url]. */
    fun needsLocalPermission(url: HttpUrl): Boolean =
        isLocal(url.host) && !isTailnet(url.host) && url.host != "localhost" && url.host != "::1" && !url.host.startsWith("127.")

    private fun ipv4(h: String): List<Int>? =
        h.split('.').takeIf { it.size == 4 }?.map { it.toIntOrNull()?.takeIf { n -> n in 0..255 } ?: return null }
}
