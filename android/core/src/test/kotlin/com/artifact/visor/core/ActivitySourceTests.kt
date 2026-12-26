package com.artifact.visor.core

import com.artifact.visor.core.FixtureServer.Companion.endingStream
import com.artifact.visor.core.FixtureServer.Companion.event
import com.artifact.visor.core.FixtureServer.Companion.heldStream
import com.artifact.visor.core.FixtureServer.Companion.json
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assumptions.assumeTrue
import org.junit.jupiter.api.Test
import java.time.Instant
import java.util.concurrent.atomic.AtomicInteger
import com.artifact.visor.core.ActivityItem.State as S

class SSEParserTests {
    private fun feed(text: String): List<SSEEvent> {
        val p = SSEParser()
        return text.split("\n").mapNotNull(p::feed)
    }

    @Test fun testFramingCommentsAndMultilineData() {
        val evs = feed(": comment\nid: 7\nevent: upsert\ndata: {\"a\":\ndata: 1}\n\nevent: ping\ndata:{}\n\ndata: x\n\nretry: 2500\n\n")
        assertEquals(4, evs.size)
        assertEquals(SSEEvent(id = "7", event = "upsert", data = "{\"a\":\n1}", retry = null), evs[0])
        assertEquals("ping", evs[1].event)
        assertEquals("{}", evs[1].data)
        assertNull(evs[1].id)
        assertEquals("message", evs[2].event)
        assertEquals(2500, evs[3].retry)
    }

    @Test fun testTheSpecExampleStream() {
        val names = feed(SharedFixture.data("events.txt").decodeToString().replace("\r\n", "\n")).map { it.event }
        assertEquals("hello", names.first())
        assertTrue("snapshot" in names)
        assertTrue("remove" in names)
    }
}

class ActivitySourceTests {
    private fun item(id: String, state: String = "running", origin: String = "escher") =
        """{"origin":"$origin","source":"hermes","id":"$id","title":"Item $id","state":"$state","updated_at":1796488413.28,"icon":"icon/visor"}"""

    private fun snapshot(items: List<String>, cursor: String) =
        """{"protocol":"activity","version":1,"origin":{"id":"escher"},"taken_at":1796488425.09,"cursor":"$cursor",
        "origins":[{"id":"escher","ok":true,"via":[]}],"items":[${items.joinToString(",")}],
        "directory":{"projects":{"visor":{"title":"Visor","icon":{"url":"icon/visor","template":false}}},"people":{}}}"""

    private fun descriptor(vararg caps: String, heartbeat: Double = 15.0) = json(
        200,
        """{"protocol":"activity","versions":[1],"origin":{"id":"escher"},
        "capabilities":[${caps.joinToString(",") { "\"$it\"" }}],"heartbeat":$heartbeat}""",
    )

    private fun hello(heartbeat: Double = 15.0, resumed: Boolean = false) =
        event("hello", """{"version":1,"origin":{"id":"escher"},"heartbeat":$heartbeat,"resumed":$resumed}""")

    private fun source(server: FixtureServer, store: ActivityStore, now: () -> Instant = Instant::now): ActivitySource =
        ActivitySource(VisorConfig.Source.activity(id = "team", url = server.base + "/"), store, now = now)!!.apply { timeScale = 0.05 }

    /** Runs [body] while [src] is started, and stops it after. */
    private fun running(src: ActivitySource, body: () -> Unit) {
        src.start()
        try {
            body()
        } finally {
            src.stop()
        }
    }

    private fun ids(store: ActivityStore) = store.visible().mapTo(HashSet()) { it.id }

    @Test fun testStreamAppliesSnapshotUpsertRemoveThenResumes() {
        val connections = AtomicInteger()
        FixtureServer { req ->
            when (req.path) {
                "/.well-known/activity" -> descriptor("snapshot", "events")
                "/activity/v1/events" ->
                    if (connections.incrementAndGet() == 1) {
                        endingStream(
                            hello() +
                                event("snapshot", snapshot(listOf(item("a"), item("b", "waiting")), "c1"), "c1") +
                                event("upsert", """{"items":[${item("c", "needs_input")}]}""", "c2") +
                                ": keepalive\n\n" +
                                event("remove", """{"items":[{"origin":"escher","source":"hermes","id":"a"}]}""", "c3") +
                                event("directory", """{"projects":{"alchemy":{"title":"Alchemy"}}}""", "c4") +
                                event("mystery", """{"x":1}""", "c5"),
                            seconds = 1,
                        )
                    } else {
                        heldStream(hello(resumed = true) + event("upsert", """{"items":[${item("d", "blocked")}]}""", "c6"))
                    }
                else -> json(404, """{"error":"Not found."}""")
            }
        }.use { server ->
            val store = ActivityStore(origin = "magritte")
            val src = source(server, store)
            running(src) {
                assertTrue(waitUntil { ids(store) == setOf("b", "c") && src.cursor == "c5" }) { "${ids(store)}" }
                assertEquals(ActivitySource.Mode.stream, src.mode)
                val first = store.visible().first()
                assertEquals(S.needsInput, first.state)
                assertEquals("escher/hermes/c", first.key)
                assertEquals(server.base + "/icon/visor", first.icon?.url, "relative references resolve against the base")
                assertEquals(server.base + "/icon/visor", store.directory().projects["visor"]?.icon?.url)
                assertEquals("Alchemy", store.directory().projects["alchemy"]?.title)
                assertEquals(SourceStatus.Health.ok, store.status("team")?.health)

                // The server drops the stream; the client reconnects with the last id and keeps its items.
                assertTrue(waitUntil { ids(store) == setOf("b", "c", "d") }) { "${ids(store)}" }
                val resumed = server.requests.filter { it.path == "/activity/v1/events" }
                assertEquals(2, resumed.size)
                assertNull(resumed[0].header("Last-Event-ID"))
                assertEquals("c5", resumed[1].header("Last-Event-ID"))
                assertEquals("text/event-stream", resumed[1].header("Accept"))
            }
        }
    }

    @Test fun testStaleItemsGoAfterTheWindow() {
        val server = FixtureServer { req ->
            if (req.path == "/.well-known/activity") descriptor("snapshot", "events")
            else heldStream(hello() + event("snapshot", snapshot(listOf(item("a")), "c1"), "c1"))
        }
        var clock = Instant.now()
        val store = ActivityStore(origin = "magritte")
        val src = source(server, store) { clock }
        running(src) {
            try {
                assertTrue(waitUntil { store.visible().size == 1 })
            } finally {
                server.close()
            }
            assertTrue(waitUntil { store.status("team")?.health == SourceStatus.Health.unavailable })
            src.checkStale()
            assertEquals(1, store.visible().size, "kept while disconnected inside the window")
            clock = clock.plusSeconds(121)
            src.checkStale()
            assertEquals(0, store.visible().size, "removed after 120 seconds")
        }
    }

    @Test fun testLivenessReconnectsASilentStream() {
        FixtureServer { req ->
            if (req.path == "/.well-known/activity") descriptor("snapshot", "events", heartbeat = 0.3) else heldStream(hello(heartbeat = 0.3))
        }.use { server ->
            running(source(server, ActivityStore())) {
                assertTrue(waitUntil(6.0) { server.requests.count { it.path == "/activity/v1/events" } >= 2 }) {
                    "no bytes for 3 heartbeats closes and reconnects"
                }
            }
        }
    }

    @Test fun testSnapshotPollingWithETagWhenThereIsNoStream() {
        FixtureServer { req ->
            when (req.path) {
                "/.well-known/activity" -> descriptor("snapshot")
                "/activity/v1/snapshot" ->
                    if (req.header("If-None-Match") == "\"v1\"") MockResponse().setResponseCode(304)
                    else json(200, snapshot(listOf(item("a")), "c1"), mapOf("ETag" to "\"v1\""))
                else -> json(404)
            }
        }.use { server ->
            val store = ActivityStore()
            val src = source(server, store)
            running(src) {
                assertTrue(waitUntil { store.visible().size == 1 })
                assertEquals(ActivitySource.Mode.snapshot, src.mode)
                assertTrue(waitUntil { server.requests.any { it.header("If-None-Match") == "\"v1\"" } })
                assertEquals(1, store.visible().size, "304 keeps state")
                assertTrue(server.requests.filter { it.path == "/activity/v1/snapshot" }.all { "states=queued,cancelled" in it.query }) {
                    "the client names the extended states it knows (3.4)"
                }
            }
        }
    }

    @Test fun testEventsEndpoint404FallsBackToSnapshot() {
        FixtureServer { req ->
            when (req.path) {
                "/.well-known/activity" -> descriptor("snapshot", "events")
                "/activity/v1/snapshot" -> json(200, snapshot(listOf(item("z")), "c1"))
                else -> json(404, """{"error":"No stream."}""")
            }
        }.use { server ->
            val store = ActivityStore()
            val src = source(server, store)
            running(src) {
                assertTrue(waitUntil { ids(store) == setOf("z") })
                assertEquals(ActivitySource.Mode.snapshot, src.mode)
            }
        }
    }

    @Test fun testLegacyFleetFallback() {
        val fleet = SharedFixture.own("fleet.json").decodeToString()
        FixtureServer { req -> if (req.path == "/api/fleet") json(200, fleet) else json(404, """{"error":"Not found."}""") }.use { server ->
            val store = ActivityStore(origin = "here")
            val src = source(server, store)
            running(src) {
                assertTrue(waitUntil { store.visible().size == 5 })
                assertEquals(ActivitySource.Mode.legacy, src.mode)
                val s1 = store.visible().first { it.id == "s1" }
                assertEquals("magritte/team/s1", s1.key)
                assertEquals(ActivityIcon(url = server.base + "/symbol/visor", template = true), s1.icon)
            }
        }
    }

    @Test fun testNotAServerAndUnauthorized() {
        val store = ActivityStore()
        FixtureServer { req ->
            if (req.path == "/.well-known/activity") json(401, """{"error":"Token required."}""") else json(404)
        }.use { server ->
            running(source(server, store)) { assertTrue(waitUntil { store.status("team")?.message == "unauthorized" }) }
        }
        FixtureServer { json(404) }.use { other ->
            running(ActivitySource(VisorConfig.Source.activity(id = "nobody", url = other.base), store)!!) {
                assertTrue(waitUntil { store.status("nobody")?.message == "not an activity server" })
            }
        }
    }

    /** Read-only check against a real board, with `VISOR_LIVE_BOARD=http://127.0.0.1:8920`. Swift's also runs discovery. */
    @Test fun testLiveBoard() {
        val url = System.getenv("VISOR_LIVE_BOARD")
        assumeTrue(url != null, "set VISOR_LIVE_BOARD")
        val store = ActivityStore()
        running(ActivitySource(VisorConfig.Source.activity(id = "live", url = url), store)!!) {
            assertTrue(waitUntil(10.0) { store.status("live")?.health == SourceStatus.Health.ok }) { "${store.status("live")}" }
        }
    }

    @Test fun testBackoffSteps() {
        for ((n, mid) in listOf(0 to 1.0, 1 to 2.0, 2 to 4.0, 3 to 8.0, 4 to 16.0, 5 to 30.0, 9 to 30.0)) {
            val b = ActivitySource.backoff(n)
            assertTrue(b >= mid * 0.8 && b <= mid * 1.2) { "$n: $b" }
        }
    }

    // Not in the Swift suite: the widget's path, and what a request carries.

    @Test fun testFetchOnceFillsTheStoreOrThrows() {
        FixtureServer { req ->
            when (req.path) {
                "/.well-known/activity" -> descriptor("snapshot", "events")
                "/activity/v1/snapshot" -> json(200, snapshot(listOf(item("a")), "c1"))
                else -> json(404)
            }
        }.use { server ->
            val store = ActivityStore()
            val config = VisorConfig.Source.activity(id = "team", url = server.base, token = "made-up").copy(headers = mapOf("X-Team" to "a"))
            runBlocking { ActivitySource(config, store)!!.fetchOnce() }
            assertEquals(setOf("a"), ids(store))
            assertEquals(SourceStatus.Health.ok, store.status("team")?.health)
            for (r in server.requests) {
                assertEquals("Bearer made-up", r.header("Authorization"))
                assertEquals("a", r.header("X-Team"))
            }
        }
        FixtureServer { json(404) }.use { server ->
            assertThrows(ActivitySource.Failure.notServer::class.java) { runBlocking { source(server, ActivityStore()).fetchOnce() } }
        }
        assertNull(ActivitySource(VisorConfig.Source.activity(id = "x", url = "ftp://h"), ActivityStore()))
    }

    @Test fun testStopEndsTheLoopAndStartResumesIt() {
        FixtureServer { req ->
            if (req.path == "/.well-known/activity") descriptor("snapshot", "events")
            else heldStream(hello() + event("snapshot", snapshot(listOf(item("a")), "c1"), "c1"))
        }.use { server ->
            val store = ActivityStore()
            val src = source(server, store)
            fun streams() = server.requests.count { it.path == "/activity/v1/events" }
            running(src) { assertTrue(waitUntil { ids(store) == setOf("a") }) }
            assertEquals(ActivitySource.Mode.stopped, src.mode)
            Thread.sleep(300)
            assertEquals(1, streams(), "a stopped source doesn't reconnect")
            assertEquals(SourceStatus.Health.ok, store.status("team")?.health, "stopping isn't a failure")
            running(src) { assertTrue(waitUntil { streams() == 2 }) }
        }
    }
}

/** The parts of the Swift ServeAndDiscoveryTests about the feed. */
class ServeTests {
    private class Sink {
        private val out = StringBuffer()
        val text: String get() = out.toString()
        val sub = ActivityFeed.Subscriber(write = { out.append(it.decodeToString()); true }, close = {}, scope = "all")
    }

    /** The Swift test reads these over HTTP and gets a 304 for the ETag; the ETag's stability is what the feed gives. */
    @Test fun testDescriptorSnapshotAndETag() {
        val store = ActivityStore(origin = "magritte")
        store.upsert(listOf(ActivityItem(id = "1", source = "ci", title = "Build", state = S.needsInput)), defaultSource = "ci")
        ActivityFeed(store).use { feed ->
            val d = parsed(feed.descriptor().encoded())
            assertEquals("activity", d["protocol"]?.stringValue)
            assertEquals("magritte", d["origin"]?.get("id")?.stringValue)
            assertTrue("events" in d["capabilities"].list.map { it.stringValue })
            val snap = feed.snapshot()
            val first = parsed(snap.body)["items"].list.first()
            assertEquals("needs_input", first["state"]?.stringValue)
            assertEquals("magritte", first["origin"]?.stringValue)
            assertEquals(snap.etag, feed.snapshot().etag)
        }
    }

    /** One Visor subscribes to another: the stream stays open and carries changes as they happen. */
    @Test fun testAVisorReadsAnotherOverTheStream() {
        val remote = ActivityStore(origin = "escher")
        remote.upsert(listOf(ActivityItem(id = "a", source = "ci", title = "A", state = S.running)), defaultSource = "ci")
        ActivityFeed(remote).use { feed ->
            FeedServer(feed).use { server ->
                val mine = ActivityStore(origin = "magritte")
                val src = ActivitySource(VisorConfig.Source.activity(id = "escher", url = server.base), mine)!!
                src.timeScale = 0.05
                src.start()
                try {
                    assertTrue(waitUntil { mine.visible().map { it.key } == listOf("escher/ci/a") }) { "${mine.visible().map { it.key }}" }
                    assertEquals(ActivitySource.Mode.stream, src.mode)
                    assertTrue(waitUntil { feed.streamCount == 1 }, "the listener keeps the stream open")

                    remote.upsert(listOf(ActivityItem(id = "b", source = "ci", title = "B", state = S.blocked)), defaultSource = "ci")
                    assertTrue(waitUntil { mine.visible().map { it.id }.toSet() == setOf("a", "b") })
                    remote.remove(source = "ci", id = "a")
                    assertTrue(waitUntil { mine.visible().map { it.id } == listOf("b") })
                    assertEquals(S.blocked, mine.visible().first().state)
                    assertEquals(1, feed.streamCount, "still the same stream")
                } finally {
                    src.stop()
                }
            }
        }
    }

    @Test fun testResumeReplaysOnlyMissedEvents() {
        val store = ActivityStore(origin = "m")
        ActivityFeed(store).use { feed ->
            val first = Sink()
            val id = feed.subscribe(null, first.sub)
            assertNotNull(id)
            feed.unsubscribe(id!!)
            val cursor = feed.cursor
            store.upsert(listOf(ActivityItem(id = "x", source = "s", title = "X", state = S.running)), defaultSource = "s")
            feed.snapshot() // flushes the change into the ring
            val second = Sink()
            feed.subscribe(cursor, second.sub)
            assertTrue("event: snapshot" in first.text)
            assertTrue("\"resumed\":true" in second.text)
            assertTrue("event: upsert" in second.text)
            assertTrue("event: snapshot" !in second.text)
            val stale = Sink()
            feed.subscribe("1-999", stale.sub)
            assertTrue("event: snapshot" in stale.text, "an unknown cursor gets a fresh snapshot")
        }
    }
}
