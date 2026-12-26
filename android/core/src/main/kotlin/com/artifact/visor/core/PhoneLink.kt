package com.artifact.visor.core

/** Which address opens an item on a phone. */
object PhoneLink {
    /** An address to try. An [appOnly] one is a web address to try only as the site's app link. */
    data class Candidate(val url: String, val appOnly: Boolean)

    /**
     * The addresses to try in order. `appOnly` ones are web addresses to try only as app links,
     * which open the site's app; the last resort is the same page in the browser.
     *
     * The relay's `discord://-/channels/…` is the desktop app's form. On a phone Discord's app takes
     * `https://discord.com/channels/…`, so a Discord link is turned into that one, also when a
     * push carries no `web_url`.
     */
    fun candidates(url: String?, web: String?): List<Candidate> {
        val app = url?.let(::allowed)
        val page = web?.let(::allowed) ?: url?.let(::discordPage)
        val out = ArrayList<Candidate>()
        if (page != null && isWeb(page)) out.add(Candidate(page, appOnly = true))
        if (app != null && !isWeb(app)) out.add(Candidate(app, appOnly = false))
        val last = page ?: app
        if (last != null && isWeb(last)) out.add(Candidate(last, appOnly = false))
        return out
    }

    /** The page for a `discord://-/channels/…` link. */
    internal fun discordPage(s: String): String? {
        val c = URLComponents.parse(s) ?: return null
        if (c.scheme?.lowercase() != "discord" || !c.path.startsWith("/channels/")) return null
        return URLComponents.parse("https://discord.com" + c.path)?.string
    }

    private fun scheme(u: String): String? = URLComponents.parse(u)?.scheme?.lowercase()

    private fun isWeb(u: String): Boolean = scheme(u).let { it == "http" || it == "https" }

    /** A file is on another machine, and a script is nobody's page. */
    private fun allowed(s: String): String? {
        val c = URLComponents.parse(s) ?: return null
        val scheme = c.scheme?.lowercase() ?: return null
        return if (scheme in setOf("file", "javascript", "data", "visor")) null else c.string
    }

    /** `visor://item?key=…`: how the widget, which can only open its own app, names a row. */
    fun item(key: String): String? =
        URLComponents(scheme = AddLink.scheme, percentEncodedHost = "item").withQueryItems(listOf(URLQueryItem("key", key))).string

    fun itemKey(link: String): String? {
        val c = URLComponents.parse(link) ?: return null
        if (c.scheme?.lowercase() != AddLink.scheme || c.host != "item") return null
        return c.queryItems?.firstOrNull { it.name == "key" }?.value
    }
}
