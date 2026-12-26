package com.artifact.visor.core

import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.time.Instant
import com.artifact.visor.core.ActivityItem.State as S

class ItemModelTests {
    @Test fun testStatesAndAliases() {
        assertEquals(S.needsInput, S.parsing("needs_input"))
        assertEquals(S.needsInput, S.parsing("Needs-Input"))
        assertEquals(S.needsInput, S.parsing("asking"))
        assertEquals(S.blocked, S.parsing("BLOCKED"))
        assertEquals(S.running, S.parsing("working"))
        assertEquals(S.running, S.parsing("busy"))
        assertEquals(S.done, S.parsing("ended"))
        assertEquals(S.done, S.parsing("finished"))
        assertEquals(S.failed, S.parsing("error"))
        assertEquals(S.failed, S.parsing("crashed"))
        assertEquals(S.idle, S.parsing("thinking"))
        assertEquals(
            listOf("user_action", "needs_input", "blocked", "running", "queued", "waiting", "failed", "cancelled", "done", "idle"),
            S.allCases.map { it.rawValue },
        )
        assertEquals(S.waiting, S.needsInput.legacy)
        assertEquals(S.waiting, S.blocked.legacy)
        assertEquals(S.running, S.running.legacy)
    }

    @Test fun testDecodesEveryFieldOfTheSnapshotFixture() {
        val obj = SharedFixture.json("snapshot.json")
        val items = VisorJSON.decodeItems(JSONValue.object_(mapOf("items" to obj["items"]!!)).encoded())
        assertEquals(5, items.size)
        val conv = items[0]
        assertEquals("magritte/hermes/20261204_052030_77d4fbe1", conv.key)
        assertEquals("conversation", conv.kind)
        assertEquals("discord", conv.platform)
        assertEquals(listOf("Flatten the notch LEDs", "Tests pass; writing the PR"), conv.summary)
        assertEquals(listOf("nicholas"), conv.people)
        assertEquals(1796488421.99, conv.stateSince!!.timeIntervalSince1970, 0.001)
        val session = items[2]
        assertEquals(S.needsInput, session.state)
        assertEquals("Allow Bash", session.ask)
        assertEquals("hermes", session.parentSource)
        assertEquals(JSONValue.string("danvers"), session.meta?.get("seat"))
        val pr = items[3]
        assertEquals(S.blocked, pr.state)
        assertEquals("Checks", pr.links?.first()?.label)
        assertEquals(VisorJSON.date("2026-12-05T16:38:54Z"), pr.updatedAt)
        assertEquals(1796488300.5, items[4].endedAt!!.timeIntervalSince1970, 0.001)
        assertEquals("task", ActivityItem(id = "x", source = "s", title = "t", state = S.running).displayKind)
    }

    @Test fun testLimitsTruncateAndRejectOversize() {
        val long = "a".repeat(900)
        val item = decode("""{"id":"a","title":"$long","detail":"$long","summary":["1","2","3"],"progress":4}""")[0]
        assertEquals(200, item.title.length)
        assertEquals(500, item.detail?.length)
        assertEquals(listOf("1", "2"), item.summary)
        assertEquals(1.0, item.progress)
        assertEquals(S.running, item.state)
        val huge = "x".repeat(17_000)
        val e = assertThrows(VisorJSON.DecodeError::class.java) { decode("""{"id":"a","title":"t","meta":{"k":"$huge"}}""") }
        assertTrue(e.tooLarge)
    }

    @Test fun testLegacyEncodingWritesFiveStatesAndISOTimes() {
        val item = ActivityItem(
            id = "a", source = "s", title = "t", state = S.needsInput, updatedAt = Instant.EPOCH, origin = "m",
            icon = ActivityIcon("symbol/x", template = true, color = "#fff"),
        )
        val legacy = parsed(VisorJSON.encoder.encode(item))
        assertEquals("waiting", legacy["state"]?.stringValue)
        assertEquals("1970-01-01T00:00:00Z", legacy["updated_at"]?.stringValue)
        assertEquals("symbol/x", legacy["icon"]?.stringValue)
        val v1 = parsed(VisorJSON.v1Encoder.encode(item))
        assertEquals("needs_input", v1["state"]?.stringValue)
        assertEquals(0.0, v1["updated_at"]?.numberValue)
        assertEquals(true, v1["icon"]?.get("template").boolValue)
        assertEquals(item, VisorJSON.decodeItem(VisorJSON.v1Encoder.encode(item)))
    }

    @Test fun testOriginIDSanitizes() {
        assertEquals("magritte", OriginID.sanitize("Magritte.local"))
        assertEquals("nick-s-macbook-pro", OriginID.sanitize("Nick's MacBook Pro"))
        assertEquals("localhost", OriginID.sanitize("--"))
    }
}

class IconTests {
    private fun decodeIcon(json: String) = decode("""{"id":"a","title":"t","icon":$json,"color":"#00c8ff","state":"running"}""")[0]

    @Test fun testLegacyStringSVGIsTemplate() {
        val icon = decodeIcon("\"https://h/icon/visor.svg\"").icon!!
        assertNull(icon.template)
        assertEquals(true, icon.templateFromURL)
        assertTrue(ActivityIcon("data:image/svg+xml;base64,AAAA").isTemplate(sniffedSVG = false))
        // No telling extension: the bytes decide, as before v1.
        assertNull(ActivityIcon("icon/visor").templateFromURL)
        assertTrue(ActivityIcon("icon/visor").isTemplate(sniffedSVG = true))
    }

    @Test fun testLegacyStringPNGIsReal() {
        val icon = decodeIcon("\"https://h/app.png?size=80\"").icon!!
        assertEquals(false, icon.templateFromURL)
        assertFalse(icon.isTemplate(sniffedSVG = false))
        assertFalse(ActivityIcon("icon/visor").isTemplate(sniffedSVG = false))
        // A legacy string writes back as a string.
        assertEquals("a.png", parsed(VisorJSON.v1Encoder.encode(decodeIcon("\"a.png\"")))["icon"]?.stringValue)
    }

    @Test fun testObjectTemplateWithColor() {
        val item = decodeIcon("""{"url":"glyph.png","template":true,"color":"#e8457a"}""")
        val icon = item.icon!!
        assertTrue(icon.isTemplate(sniffedSVG = false), "a PNG can be a template")
        assertEquals(ActivityIcon.Tint.hex("#e8457a"), icon.tint(item))
        assertFalse(ActivityIcon("a.svg", template = false).isTemplate(sniffedSVG = true))
    }

    @Test fun testObjectTemplateWithoutColorFallsBackToItemColorThenStateThenText() {
        var item = decodeIcon("""{"url":"symbol/visor","template":true}""")
        val icon = item.icon!!
        assertEquals(ActivityIcon.Tint.hex("#00c8ff"), icon.tint(item))
        item = item.copy(color = null)
        assertEquals(ActivityIcon.Tint.state(S.running), icon.tint(item))
        item = item.copy(state = S.needsInput)
        assertEquals(ActivityIcon.Tint.state(S.needsInput), icon.tint(item))
        item = item.copy(state = S.done)
        assertEquals(ActivityIcon.Tint.text, icon.tint(item))
        item = item.copy(color = "nonsense")
        assertEquals(ActivityIcon.Tint.text, icon.tint(item))
    }

    @Test fun testDirectoryIconsAndRelativeResolution() {
        val dir = ActivityDirectory.fromJSON(SharedFixture.json("snapshot.json")["directory"]!!)!!
        val visor = dir.projects["visor"]!!
        assertEquals(false, visor.icon?.template)
        assertEquals(true, visor.symbol?.template)
        assertEquals("https://github.com/example.png?size=80", dir.people["nicholas"]?.avatar?.url)
        val base = "https://mux.example.ts.net/".toHttpUrl()
        assertEquals("https://mux.example.ts.net/icon/visor", visor.icon?.resolved(base)?.url)
        assertEquals("https://a/b", ActivityIcon("https://a/b").resolved(base).url)
    }
}

class StoreV1Tests {
    private fun item(
        id: String, state: S = S.running, origin: String = "", via: List<String>? = null, updated: Double = 0.0, source: String = "claude-code",
    ) = ActivityItem(id = id, source = source, title = id, state = state, updatedAt = currentDate().addingTimeInterval(updated), origin = origin, via = via)

    @Test fun testOriginDefaultsAndKeyIdentity() {
        val store = ActivityStore(origin = "magritte")
        store.upsert(listOf(item("a")), defaultSource = "x")
        store.upsert(listOf(item("a", origin = "escher")), defaultSource = "x")
        assertEquals(setOf("magritte/claude-code/a", "escher/claude-code/a"), store.visible().map { it.key }.toSet())
    }

    @Test fun testPathPreferenceLocalThenViaThenNewest() {
        val store = ActivityStore(origin = "magritte")
        store.replacePath("remote:relay", with = listOf(item("s", S.waiting, "magritte", listOf("relay"), 0.0)))
        store.replacePath("remote:board", with = listOf(item("s", S.blocked, "magritte", emptyList(), -50.0)))
        assertEquals(S.blocked, store.visible().first().state, "shorter via wins over newer")
        store.upsert(listOf(item("s", S.needsInput, updated = -100.0)), defaultSource = "claude-code")
        assertEquals(1, store.visible().size)
        assertEquals(S.needsInput, store.visible().first().state, "local wins")
        store.remove(source = "claude-code")
        assertEquals(S.blocked, store.visible().first().state, "falls back when the local path goes")
        store.removePath("remote:board")
        assertEquals(S.waiting, store.visible().first().state)
        store.replacePath("remote:other", with = listOf(item("s", S.running, "magritte", listOf("relay"), 10.0)))
        assertEquals(S.running, store.visible().first().state, "equal via: newest wins")
    }

    @Test fun testPolledCopyOfAServedItemIsHidden() {
        val store = ActivityStore(origin = "hg")
        store.replace(source = "Multiplexer", with = listOf(
            item("s", origin = "magritte"), item("only", origin = "magritte"), item("s", origin = "escher"), item("s", origin = "hg"),
        ))
        store.replacePath("remote:magritte", with = listOf(item("s", origin = "magritte", source = "hermes")))
        assertEquals(
            setOf("magritte/hermes/s", "magritte/Multiplexer/only", "escher/Multiplexer/s", "hg/Multiplexer/s"),
            store.visible().map { it.key }.toSet(),
        )
        store.removePath("remote:magritte")
        assertTrue(store.visible().any { it.key == "magritte/Multiplexer/s" }, "the poll covers for a server that went away")
    }

    @Test fun testDisplayOrderAndRemoteItemsIgnoreLocalTTL() {
        val store = ActivityStore(origin = "m")
        store.upsert(listOf(
            item("r", S.running), item("w", S.waiting), item("n", S.needsInput), item("b", S.blocked),
            item("f", S.failed), item("d", S.done), item("i", S.idle),
        ), defaultSource = "x")
        assertEquals(listOf("n", "b", "r", "w", "f", "d", "i"), store.visible().map { it.id })
        store.replacePath("remote:x", with = listOf(item("old", S.done, origin = "e", updated = -7200.0)))
        assertTrue(store.visible().any { it.id == "old" }, "the server governs remote items")
        store.upsert(listOf(item("oldlocal", S.done, updated = -7200.0)), defaultSource = "x")
        assertFalse(store.visible().any { it.id == "oldlocal" })
        store.upsert(listOf(item("ttl", S.running, updated = -20.0).copy(ttl = 10.0)), defaultSource = "x")
        assertFalse(store.visible().any { it.id == "ttl" })
    }

    @Test fun testDirectoryMergeLocalWins() {
        val store = ActivityStore(origin = "m")
        fun project(t: String) = ActivityDirectory.Project(title = t)
        store.setDirectory(ActivityDirectory(projects = mapOf("visor" to project("Remote"))), path = "remote:a")
        store.mergeDirectory(ActivityDirectory.Patch(projects = mapOf("visor" to project("Local"))), path = ActivityStore.localPath)
        assertEquals("Local", store.directory().projects["visor"]?.title)
        store.mergeDirectory(ActivityDirectory.Patch(projects = mapOf("visor" to null)), path = ActivityStore.localPath)
        assertEquals("Remote", store.directory().projects["visor"]?.title)
    }

    /** The decoding half of PushV1Tests.testDirectoryBesideItemsAnd413; the HTTP statuses are the push server's. */
    @Test fun testDirectoryBesideItemsAndOversize() {
        val body = VisorJSON.decodeBody(
            """{"items":[{"id":"1","title":"t"}],"directory":{"projects":{"visor":{"title":"Visor","icon":{"url":"a.png","template":false}}}}}""".toByteArray(),
        )
        assertEquals(false, body.directory?.projects?.get("visor")?.icon?.template)
        assertEquals(listOf("1"), body.items.map { it.id })
        val e = assertThrows(VisorJSON.DecodeError::class.java) { decode("""{"id":"1","title":"${"x".repeat(17_000)}"}""") }
        assertTrue(e.tooLarge)
    }
}
