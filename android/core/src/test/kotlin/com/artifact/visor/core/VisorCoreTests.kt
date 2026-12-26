package com.artifact.visor.core

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.time.Instant
import com.artifact.visor.core.ActivityItem.State as S

class AdapterTests {
    @Test fun testMultiplexerMapsAgentsAndSkipsIdleCron() {
        val items = MultiplexerAdapter.items(SharedFixture.own("fleet.json"))
        assertEquals(listOf("s1", "s2", "s4", "c2", "s3"), items.map { it.id })
        assertEquals(setOf("magritte"), items.map { it.origin }.toSet())
        val s1 = items[0]
        assertEquals(S.running, s1.state)
        assertEquals("Notch panel prototype", s1.title)
        assertEquals("visor", s1.project)
        assertEquals("discord://-/channels/1/2", s1.url)
        assertEquals("https://discord.com/channels/1/2", s1.webURL)
        assertEquals(1796406093.4, s1.updatedAt.timeIntervalSince1970, 0.001)
        assertEquals(S.idle, items[1].state)
        assertNull(items[1].detail, "empty detail becomes null")
        assertEquals("https://example.slack.com/archives/C1/p2", items[1].url, "falls back to the web link")
        assertEquals("discord://-/channels/1/3", items[2].url, "a wrapped thread opens the thread, not the wrap post")
        assertEquals("https://discord.com/channels/1/3", items[2].webURL)
        assertEquals(S.done, items[4].state)
        assertEquals(ActivityIcon("/symbol/visor", template = true), s1.icon, "a project without an icon falls back to its symbol")
        assertEquals(ActivityIcon("/icon/alchemy", template = false), items[1].icon)
        assertNull(items[3].icon, "an item without a project has no icon")
    }

    @Test fun testVisorFormatAcceptsOneManyOrWrapped() {
        val one = """{"id":"a","title":"Build","state":"running","progress":0.5,"updated_at":"2026-12-04T10:00:00Z"}"""
        val many = """[$one,{"id":"b","title":"Deploy"}]"""
        assertEquals(1, decode(one).size)
        assertEquals(2, decode(many).size)
        val w = decode("""{"items":$many}""")
        assertEquals(listOf("a", "b"), w.map { it.id })
        assertEquals(0.5, w[0].progress)
        assertEquals(S.running, w[1].state, "state defaults to running")
        assertThrows(VisorJSON.DecodeError::class.java) { decode("""{"nope":1}""") }
    }

    @Test fun testFormatIsInferred() {
        val fleet = """{"schema":1,"hosts":[{"name":"m","ok":true,"snapshot":{"agents":[{"id":"a1","state":"working","title":"Build"}]}}]}""".toByteArray()
        val own = """{"items":[{"id":"x","title":"X","state":"running"}]}""".toByteArray()
        assertEquals("multiplexer", ActivityAdapters.items(fleet).format)
        assertEquals("visor", ActivityAdapters.items(own).format)
        // A wrong saved format falls through to the one that reads the response.
        val read = ActivityAdapters.items(fleet, preferred = "visor")
        assertEquals("multiplexer", read.format)
        // v1 keys items by origin, source and id, so the host is the origin, not an id prefix.
        assertEquals(listOf("a1"), read.items.map { it.id })
        assertEquals(listOf("m"), read.items.map { it.origin })
        assertThrows(VisorJSON.DecodeError::class.java) { ActivityAdapters.items("""{"nope":1}""".toByteArray()) }
    }

    @Test fun testHexColor() {
        assertEquals(HexColor(1.0, 128.0 / 255, 0.0), HexColor("#ff8000"))
        assertEquals(HexColor(0.0, 1.0, 0.0), HexColor("0f0"))
        assertEquals(128.0 / 255, HexColor("#00000080")?.alpha)
        assertNull(HexColor("#12345"))
        assertNull(HexColor("green"))
        assertEquals("#7c3aed", decode("""{"id":"a","title":"A","color":"#7c3aed"}""")[0].color)
    }
}

class StoreTests {
    @Test fun testReplaceUpsertRemoveAndOrdering() {
        var clock = Instant.ofEpochSecond(1_000_000)
        val store = ActivityStore(origin = "m", now = { clock })
        store.replace(source = "mux", with = listOf(
            ActivityItem(id = "1", source = "", title = "idle", state = S.idle, updatedAt = clock),
            ActivityItem(id = "2", source = "", title = "run", state = S.running, updatedAt = clock.addingTimeInterval(-5.0)),
        ))
        store.upsert(listOf(ActivityItem(id = "x", source = "", title = "ask", state = S.waiting, updatedAt = clock)), defaultSource = "webhook")
        assertEquals(listOf("run", "ask", "idle"), store.visible().map { it.title }, "section 3 order: running before waiting")
        assertEquals(2, store.activeCount)

        store.replace(source = "mux", with = emptyList())
        assertEquals(listOf("m/webhook/x"), store.visible().map { it.key })

        store.upsert(listOf(ActivityItem(id = "d", source = "ci", title = "failed", state = S.failed, updatedAt = clock)), defaultSource = "webhook")
        clock = clock.addingTimeInterval(31.0 * 60)
        assertFalse(store.visible().any { it.id == "d" }, "failed items expire after 30 minutes")
        assertEquals(1, store.remove(source = "webhook", id = "x"))
    }

    // From IngestTests, which otherwise covers the push server.

    @Test fun testSortOrders() {
        val now = currentDate()
        val store = ActivityStore(now = { now })
        store.upsert(listOf(
            ActivityItem(id = "a", source = "zeta", title = "A", state = S.idle, updatedAt = now),
            ActivityItem(id = "b", source = "alpha", title = "B", state = S.running, updatedAt = now.addingTimeInterval(-60.0)),
            ActivityItem(id = "c", source = "alpha", title = "C", state = S.waiting, updatedAt = now.addingTimeInterval(-120.0)),
        ), defaultSource = "push")
        assertEquals(listOf("c", "b", "a"), store.visible(ActivitySort.status).map { it.id }, "next before working before idle")
        assertEquals(listOf("a", "b", "c"), store.visible(ActivitySort.recency).map { it.id })
        assertEquals(listOf("b", "c", "a"), store.visible(ActivitySort.source).map { it.id })
        store.upsert(listOf(ActivityItem(id = "d", source = "beta", title = "D", state = S.idle, updatedAt = now)), defaultSource = "push")
        assertEquals(listOf("b", "c", "d", "a"), store.visible(ActivitySort.source).map { it.id })
    }

    @Test fun testStatusSortGroups() {
        val now = currentDate()
        val store = ActivityStore(origin = "hg", now = { now })
        fun item(id: String, state: S, unread: Boolean = false, age: Double = 0.0) =
            ActivityItem(id = id, source = "s", title = id, state = state, updatedAt = now.addingTimeInterval(-age), unread = unread)
        store.upsert(listOf(
            item("idle", S.idle), item("done", S.done, age = 5.0), item("run", S.running), item("queued", S.queued, age = 5.0),
            item("next", S.waiting), item("unread", S.waiting, unread = true, age = 30.0),
            item("unreadRun", S.running, unread = true, age = 40.0), item("ask", S.needsInput, age = 60.0),
            item("blocked", S.blocked, age = 50.0), item("failed", S.failed, age = 70.0),
        ), defaultSource = "push")
        assertEquals(
            listOf("unread", "blocked", "ask", "failed", "next", "run", "queued", "unreadRun", "idle", "done"),
            store.visible(ActivitySort.status).map { it.id },
        )
    }

    @Test fun testAgentMarkMatchesSourceNames() {
        assertEquals(AgentMark.claude, AgentMark.match("claude-code"))
        assertEquals(AgentMark.claude, AgentMark.match("Claude Code"))
        assertEquals(AgentMark.chatgpt, AgentMark.match("codex"))
        assertEquals(AgentMark.gemini, AgentMark.match("gemini-cli"))
        assertEquals(AgentMark.vscode, AgentMark.match("VS Code"))
        assertEquals(AgentMark.lmstudio, AgentMark.match("lm_studio"))
        assertEquals(AgentMark.multiplexer, AgentMark.match("multiplexer"))
        assertEquals(AgentMark.multiplexer, AgentMark.match("mux"))
        assertNull(AgentMark.match("ci"))
        assertNull(AgentMark.match(""))
    }
}

class StatusTests {
    @Test fun testStatusGroupsBeforeLocal() {
        val now = currentDate()
        val store = ActivityStore(origin = "hg", now = { now })
        val remote = ActivityItem(id = "r", source = "", title = "remote ask", state = S.needsInput, updatedAt = now, origin = "falken")
        val here = ActivityItem(id = "h", source = "", title = "local run", state = S.running, updatedAt = now, origin = "hg")
        store.upsert(listOf(remote, ActivityItem(id = "l", source = "", title = "local idle", state = S.idle, updatedAt = now), here), defaultSource = "w")
        assertEquals(listOf("remote ask", "local run", "local idle"), store.visible(ActivitySort.status).map { it.title })
        assertEquals(listOf("remote ask", "local run", "local idle"), store.visible().map { it.title }, "protocol order is unchanged")
        assertFalse(store.isLocal(remote))
        assertTrue(store.isLocal(here))
    }

    @Test fun testReadingUnreadClearsItUntilUpdated() {
        var clock = currentDate()
        val store = ActivityStore(now = { clock })
        val item = ActivityItem(id = "u", source = "w", title = "U", state = S.waiting, updatedAt = clock, unread = true)
        store.upsert(listOf(item), defaultSource = "w")
        store.markRead(store.visible().first())
        assertEquals(false, store.visible().first().unread)
        assertEquals(S.waiting, store.visible().first().state, "reading does not change the state")
        clock = clock.addingTimeInterval(5.0)
        store.upsert(listOf(item.copy(updatedAt = clock)), defaultSource = "w")
        assertEquals(true, store.visible().first().unread, "a newer update is unread again")
    }

    @Test fun testClearingAnErrorHidesItUntilItFailsAgain() {
        val t = Instant.ofEpochSecond(1_000_000)
        val store = ActivityStore(now = { t })
        var saved = emptyMap<String, String>()
        store.onCleared = { saved = it }
        var item = ActivityItem(id = "d", source = "w", title = "D", state = S.blocked, updatedAt = t, reason = "error", stateSince = t)
        store.upsert(listOf(item), defaultSource = "w")
        store.clearError(store.visible().first())
        assertTrue(store.visible(ActivitySort.status).isEmpty())
        assertEquals(1, store.visible().size, "what this Mac serves keeps it")

        item = item.copy(updatedAt = t.addingTimeInterval(5.0))
        store.upsert(listOf(item), defaultSource = "w")
        assertTrue(store.visible(ActivitySort.status).isEmpty(), "an update to the same failure stays cleared")

        val relaunched = ActivityStore(now = { t })
        relaunched.restoreCleared(saved)
        relaunched.upsert(listOf(item), defaultSource = "w")
        relaunched.origin = store.origin
        assertTrue(relaunched.visible(ActivitySort.status).isEmpty(), "a relaunch keeps it cleared")

        item = item.copy(state = S.running, reason = null, stateSince = t.addingTimeInterval(10.0))
        store.upsert(listOf(item), defaultSource = "w")
        assertEquals(1, store.visible(ActivitySort.status).size, "running again, it shows")
        item = item.copy(state = S.blocked, reason = "error", stateSince = t.addingTimeInterval(20.0))
        store.upsert(listOf(item), defaultSource = "w")
        assertEquals(1, store.visible(ActivitySort.status).size, "a new failure shows")
    }

    @Test fun testOnlyErrorsCanBeCleared() {
        val store = ActivityStore()
        for (s in S.allCases) {
            assertEquals(s == S.blocked || s == S.failed, ActivityStore.clearable(ActivityItem(id = "x", source = "w", title = "X", state = s)), s.rawValue)
        }
        val pinned = ActivityItem(id = "p", source = "w", title = "P", state = S.failed).withPinned(true)
        store.upsert(listOf(pinned), defaultSource = "w")
        store.clearError(pinned)
        assertEquals(1, store.visible(ActivitySort.status).size)
    }
}
