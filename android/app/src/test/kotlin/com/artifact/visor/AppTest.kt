package com.artifact.visor

import com.artifact.visor.core.ActivityDirectory
import com.artifact.visor.core.ActivityItem
import com.artifact.visor.core.ChatNotice
import com.artifact.visor.core.JSONValue
import com.artifact.visor.core.NoticeSound
import com.artifact.visor.core.RowText
import com.artifact.visor.core.StateLook
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.time.Instant

class AppTest {
    private val at = Instant.ofEpochSecond(1_800_000_000)

    private fun item(id: String, state: ActivityItem.State = ActivityItem.State.running) =
        ActivityItem(id = id, source = "cron", title = "📬 Title $id", detail = "detail $id", state = state, url = "https://example.com/$id", updatedAt = at)

    @Test fun everySymbolHasADrawing() {
        val names = ActivityItem.State.entries.flatMap { s ->
            (listOf(null) + StateLook.phrases.keys).mapNotNull { StateLook(s, it).symbol }
        }.toSet()
        assertEquals(names, Symbols.all.keys)
        assertEquals(Symbols.fallback, Symbols.of("no.such.symbol"))
    }

    @Test fun boardSurvivesStorage() {
        val b = Board(listOf(item("1"), item("2", ActivityItem.State.needsInput)), ActivityDirectory(), at, demo = true)
        assertEquals("2", b.rows.first().title.last().toString())
        assertEquals("📬", b.rows.first().emoji)
        assertEquals(b, Board.fromJSON(JSONValue.parse(b.toJSON().encodedString())!!))
    }

    @Test fun boardHidesPrivateItems() {
        val secret = item("1").copy(isPrivate = true, webURL = "https://example.com/web", ask = "secret ask")
        val b = Board(listOf(secret), ActivityDirectory(), at)
        assertEquals(RowText.privateTitle, b.rows.single().title)
        assertEquals("visor://open", b.rows.single().link)
        val json = b.toJSON().encodedString()
        for (word in listOf("Title 1", "detail 1", "secret ask", "example.com")) assertFalse(word in json, word)
    }

    @Test fun cleartextStaysLocal() {
        for (h in listOf("localhost", "studio", "studio.local", "10.0.2.2", "192.168.1.4", "172.16.0.1", "100.100.1.1", "127.0.0.1", "::1", "fd7a::1", "fe80::1")) {
            assertTrue(Net.isLocal(h), h)
        }
        for (h in listOf("example.com", "mux.blue-sun.ts.net", "8.8.8.8", "172.32.0.1", "100.128.0.1", "2001:db8::1", "10.0.0.1.example.com")) {
            assertFalse(Net.isLocal(h), h)
        }
    }

    @Test fun onlyTheLocalNetworkNeedsPermission() {
        for (u in listOf("http://192.168.1.4", "http://studio.local")) assertTrue(Net.needsLocalPermission(u.toHttpUrl()), u)
        for (u in listOf("https://mux.blue-sun.ts.net", "http://100.100.1.1", "http://localhost:8080", "http://127.0.0.1")) {
            assertFalse(Net.needsLocalPermission(u.toHttpUrl()), u)
        }
    }

    @Test fun dataURLs() {
        assertArrayEquals("<svg/>".toByteArray(), Icons.dataURL("data:image/svg+xml;base64,PHN2Zy8+"))
        assertArrayEquals("<svg a='é'/>".toByteArray(), Icons.dataURL("data:image/svg+xml,%3Csvg a='%C3%A9'/%3E"))
        assertNull(Icons.dataURL("data:image/png"))
    }

    @Test fun addresses() {
        assertEquals("http://studio:8080", address(" http://studio:8080/ "))
        for (s in listOf("studio", "ftp://studio", "https://", "")) assertNull(address(s), s)
    }

    /** A channel names its sound's resource by a string, which the compiler can't check. */
    @Test fun everySoundIsAResource() {
        val raw = R.raw::class.java.fields.map { it.name }.toSet()
        val named = NoticeSound.entries.flatMap { s -> ChatNotice.Change.entries.mapNotNull(s::file) }.map(Notices::resource)
        assertEquals(8, named.size)
        for (n in named) assertTrue(n in raw, n)
    }

    @Test fun ages() {
        fun a(s: Long) = age(at, at.plusSeconds(s))
        assertEquals(listOf("now", "1m", "59m", "1h", "1d"), listOf(a(59), a(60), a(3599), a(3600), a(86400)))
    }
}
