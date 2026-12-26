package com.artifact.visor.core

import kotlinx.coroutines.runBlocking
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.net.URLEncoder
import com.artifact.visor.core.AddLink.Failure

private fun encoded(s: String): String = URLEncoder.encode(s, Charsets.UTF_8).replace("+", "%20")

class AddLinkTests {
    private fun proposal(link: String, existing: List<VisorConfig.Source> = emptyList()): AddLink.Proposal =
        (AddLink.parse(link, existing) as AddLink.Action.add).proposal

    private fun failure(link: String): Failure? = try {
        AddLink.parse(link, emptyList())
        null
    } catch (e: Failure) {
        e
    }

    @Test fun testActivityLink() {
        val p = proposal("visor://add?url=https://mux.blue-sun.ts.net/&name=Multiplexer")
        assertEquals("activity", p.source.kind)
        assertEquals("https://mux.blue-sun.ts.net", p.source.url)
        assertEquals("multiplexer", p.source.id)
        assertEquals("Multiplexer", p.name)
        assertNull(p.existing)
        assertTrue(p.source.enabled)
    }

    @Test fun testPollLinkKeepsQuery() {
        val p = proposal("visor://add?kind=poll&url=" + encoded("https://h.example/api/items?team=a"))
        assertEquals("poll", p.source.kind)
        assertEquals("https://h.example/api/items?team=a", p.source.url)
        assertEquals("h.example", p.source.id)
        assertEquals("h.example", p.name)
    }

    @Test fun testOpenAndPathForm() {
        assertEquals(AddLink.Action.open, AddLink.parse("visor://open", emptyList()))
        assertEquals("http://127.0.0.1:8920", proposal("visor:add?url=http://127.0.0.1:8920").source.url)
    }

    @Test fun testRejects() {
        assertEquals(Failure.unsupportedScheme("file"), failure("visor://add?url=file:///etc/passwd"))
        assertEquals(Failure.unsupportedScheme("javascript"), failure("visor://add?url=javascript:alert(1)"))
        assertEquals(Failure.unsupportedScheme("ftp"), failure("visor://add?url=ftp://h/x"))
        assertEquals(Failure.missingURL, failure("visor://add?name=X"))
        assertEquals(Failure.missingURL, failure("visor://add?url="))
        assertEquals(Failure.badURL, failure("visor://add?url=https://"))
        val info = "me:pw"
        assertEquals(Failure.credentialsInURL, failure("visor://add?url=https://$info@h.example"))
        assertEquals(Failure.unknownKind("exec"), failure("visor://add?url=https://h.example&kind=exec"))
        assertEquals(Failure.unknownAction("remove"), failure("visor://remove?url=https://h.example"))
        assertEquals(Failure.notVisorLink, failure("https://h.example"))
        assertEquals(Failure.tooLong, failure("visor://add?url=https://h.example/" + "a".repeat(2100)))
        assertEquals(Failure.tooLong, failure("visor://add?url=https://h.example&name=" + "a".repeat(5000)))
    }

    @Test fun testNeverTakesCredentialsAndIgnoresUnknownParams() {
        val extra = listOf("token" to "abc", "headers" to "Authorization:x", "scope" to "local", "interval" to "1", "utm" to "y")
        val p = proposal("visor://add?url=https://h.example&" + extra.joinToString("&") { (k, v) -> "$k=$v" })
        assertNull(p.source.token)
        assertNull(p.source.headers)
        assertEquals("all", p.source.scope)
        assertEquals(5.0, p.source.interval)
    }

    @Test fun testIDsAndNames() {
        assertEquals("team-board-prod", proposal("visor://add?url=https://h.example&name=" + encoded("Team Board / Prod!")).source.id)
        assertEquals("h.example", proposal("visor://add?url=https://H.Example&name=%E2%9C%A8").source.id)
        val long = proposal("visor://add?url=https://h.example&name=" + "abc ".repeat(40))
        assertTrue(long.source.id.length <= AddLink.maxIDLength)
        assertTrue(long.name.length <= AddLink.maxNameLength)
        assertEquals("A B", proposal("visor://add?url=https://h.example&name=A%0A%09B").name)
        val existing = listOf(VisorConfig.Source("Multiplexer", "https://other"), VisorConfig.Source("multiplexer-2", "https://other2"))
        assertEquals("multiplexer-3", proposal("visor://add?url=https://mux.example&name=Multiplexer", existing).source.id)
    }

    @Test fun testExistingSourceIsFound() {
        val s = VisorConfig.Source.activity(id = "team", url = "https://mux.blue-sun.ts.net").copy(enabled = false)
        val p = proposal("visor://add?url=HTTPS://MUX.blue-sun.ts.net/&name=Multiplexer", listOf(VisorConfig.Source("x", "https://a"), s))
        assertEquals(1, p.existing)
        assertEquals("team", p.source.id)
        // A poll source at the same URL is a different source.
        assertNull(proposal("visor://add?url=https://mux.blue-sun.ts.net&kind=poll", listOf(s)).existing)
    }

    @Test fun testDescribe() = runBlocking {
        FixtureServer { req ->
            if (req.path == "/.well-known/activity") {
                FixtureServer.json(
                    200, """{"protocol":"activity","versions":[1],"origin":{"id":"magritte","name":"Magritte"},"capabilities":["snapshot"]}""",
                )
            } else {
                FixtureServer.json(404)
            }
        }.use { server -> assertEquals(AddLink.Descriptor(originID = "magritte", name = "Magritte"), AddLink.describe(server.base)) }
        assertNull(AddLink.describe("http://127.0.0.1:1", timeout = 1.0))
    }
}

/** The Swift PaseoDaemonTests about URLs, passwords and links; the daemon itself is read only on the Mac. */
class PaseoLinkTests {
    /** Made up; must never appear in anything Visor shows or logs. */
    private val password = "made-up-pw-7Q4zX"

    private fun link(vararg items: Pair<String, String>) =
        URLComponents.parse("visor://add")!!.withQueryItems(items.map { URLQueryItem(it.first, it.second) }).string

    private fun proposal(link: String) = (AddLink.parse(link, emptyList()) as AddLink.Action.add).proposal

    @Test fun testEndpointAcceptsPaseoFormsAndUserInfo() {
        // Paseo's own URL form (host-target.ts:135): ?password=, removed from the URL dialled.
        var e = PaseoWire.endpoint("ws://mini.example:6767/ws?password=$password")
        assertEquals("ws://mini.example:6767/ws", e.url)
        assertEquals(password, e.password)
        // Path `/` becomes `/ws`, like websocketTarget.
        assertEquals("wss://mini.example:6767/ws", PaseoWire.endpoint("wss://mini.example:6767/").url)
        // Connection URI (daemon-endpoints.ts:155).
        e = PaseoWire.endpoint("tcp://mini.example:7000?ssl=true&password=$password")
        assertEquals("wss://mini.example:7000/ws", e.url)
        assertEquals(password, e.password)
        // User info, which Paseo itself rejects: moved to the hello.
        e = PaseoWire.endpoint("ws://:$password@mini.example:6767/ws")
        assertEquals("ws://mini.example:6767/ws", e.url)
        assertEquals(password, e.password)
        assertThrows(PaseoWire.EndpointError.userName::class.java) { PaseoWire.endpoint("ws://bob:$password@mini.example:6767/ws") }
        assertThrows(PaseoWire.EndpointError.unsupportedScheme::class.java) { PaseoWire.endpoint("http://mini.example:6767/ws") }
        // The config field, and the URL winning over it.
        assertEquals("field-pw", PaseoWire.endpoint("ws://h:6767/ws", "field-pw").password)
        assertEquals("url-pw", PaseoWire.endpoint("ws://h:6767/ws?password=url-pw", "field-pw").password)
        assertNull(PaseoWire.endpoint("ws://h:6767/ws", "").password)
        assertFalse(password in e.description)
    }

    @Test fun testRedactAndMask() {
        for (raw in listOf(
            "ws://h:6767/ws?password=$password", "ws://:$password@h:6767/ws",
            "tcp://h:6767?ssl=true&password=$password", "not a url password=$password",
        )) {
            assertFalse(password in PaseoWire.redact(raw), raw)
        }
        assertEquals("ws://h:6767/ws?password=redacted", PaseoWire.redact("ws://h:6767/ws?password=x"))
        assertEquals("https://board.example/activity", PaseoWire.redact("https://board.example/activity"))
        assertFalse(PaseoWire.mask(password).any { it in password })
    }

    @Test fun testAddLinkCarriesAPaseoPasswordMasked() {
        val full = link("kind" to "paseo", "url" to "ws://mini.example:6767/ws?password=$password", "name" to "Mini")
        val p = proposal(full)
        assertEquals("paseo", p.source.kind)
        assertEquals("ws://mini.example:6767/ws", p.source.url)
        assertEquals(password, p.source.password)
        assertNotNull(p.maskedPassword)
        assertFalse(password in p.maskedPassword!!)
        assertFalse(password in AddLink.redacted(full))
        assertFalse(password in p.source.redactedURL)
        assertFalse(password in p.toString(), "nor in what a log would print")

        // User info and a separate parameter.
        assertEquals(password, proposal(link("kind" to "paseo", "url" to "ws://:$password@mini.example:6767/ws")).source.password)
        val separate = link("kind" to "paseo", "url" to "ws://mini.example:6767/ws", "password" to password)
        assertEquals(password, proposal(separate).source.password)
        assertFalse(password in AddLink.redacted(separate))
        // No password: none proposed.
        val none = proposal(link("kind" to "paseo", "url" to "ws://mini.example:6767/ws"))
        assertNull(none.source.password)
        assertNull(none.maskedPassword)
    }

    @Test fun testOtherKindsStillRefuseCredentials() {
        assertThrows(Failure::class.java) { AddLink.parse(link("url" to "https://u:$password@board.example"), emptyList()) }
        val p = proposal(link("url" to "https://board.example", "password" to password))
        assertNull(p.source.password, "a password parameter is ignored for activity")
        assertThrows(Failure::class.java) { AddLink.parse(link("kind" to "paseo", "url" to "https://mini.example:6767/ws"), emptyList()) }
    }
}
