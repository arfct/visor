package com.artifact.visor.core

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.time.Instant
import com.artifact.visor.core.ActivityItem.Ref
import com.artifact.visor.core.ActivityItem.State as S

/** `pinned` (sorts first under every sort) and `refs` (identities carried, never followed). */
class PinnedRefsTests {
    private fun item(json: String): ActivityItem = VisorJSON.decodeItem(json.toByteArray())
    private fun encoded(i: ActivityItem, e: VisorJSON.Encoder = VisorJSON.v1Encoder): JSONValue = parsed(e.encode(i))
    private fun ActivityStore.ids(sort: ActivitySort, pinnedFirst: Boolean = true) = visible(sort, pinnedFirst).map { it.id }

    // pinned

    @Test fun testPinnedSortsFirstInEverySortMode() {
        val now = Instant.now()
        val store = ActivityStore(origin = "here", now = { now })
        val pin = ActivityItem(
            id = "p", source = "zeta", title = "Coordinator", state = S.idle, updatedAt = now.minusSeconds(3600), origin = "elsewhere",
        ).withPinned(true)
        val pin2 = ActivityItem(id = "q", source = "omega", title = "Second pin", state = S.done, updatedAt = now.minusSeconds(60)).withPinned(true)
        store.upsert(
            listOf(
                pin, pin2,
                ActivityItem(id = "a", source = "alpha", title = "A", state = S.needsInput, updatedAt = now),
                ActivityItem(id = "b", source = "beta", title = "B", state = S.running, updatedAt = now.minusSeconds(10)),
            ),
            defaultSource = "push",
        )
        // Among pinned the sort applies: status puts this device's first, then state order.
        assertEquals(listOf("q", "p", "a", "b"), store.ids(ActivitySort.status))
        assertEquals(listOf("q", "p", "a", "b"), store.ids(ActivitySort.recency))
        assertEquals(listOf("q", "p", "a", "b"), store.ids(ActivitySort.source), "omega before zeta")
        // Newer unpinned items never overtake a pinned one.
        store.upsert(listOf(ActivityItem(id = "c", source = "aaa", title = "C", state = S.needsInput, updatedAt = now)), defaultSource = "push")
        for (s in ActivitySort.allCases) assertEquals(listOf("p", "q"), store.ids(s).take(2).sorted(), s.rawValue)
    }

    @Test fun testPinIndexOrdersPinnedItemsAndPinnedFirstCanBeOff() {
        val store = ActivityStore(origin = "here")
        store.upsert(
            listOf(
                item("""{"id":"plain","title":"t","state":"needs_input","pinned":true}"""),
                item("""{"id":"two","title":"t","state":"running","pinned":2}"""),
                item("""{"id":"zero","title":"t","state":"idle","pinned":0}"""),
                item("""{"id":"ask","title":"t","state":"blocked","updated_at":1}"""),
            ).map { it.copy(ttl = 1e12) },
            defaultSource = "push",
        )
        for (s in ActivitySort.allCases) assertEquals(listOf("zero", "two", "plain", "ask"), store.ids(s), s.rawValue)
        assertEquals(listOf("plain", "ask", "two", "zero"), store.ids(ActivitySort.status, pinnedFirst = false))
    }

    @Test fun testMergedRowTakesTheLowestPinIndex() {
        val plain = item("""{"id":"1","title":"t"}""")
        val pin = item("""{"id":"1","title":"t","pinned":true}""")
        val one = item("""{"id":"1","title":"t","pinned":1}""")
        val four = item("""{"id":"1","title":"t","pinned":4}""")
        assertEquals(1, ActivityStore.merge(four, hiding = one).pinIndex)
        assertEquals(4, ActivityStore.merge(pin, hiding = four).pinIndex)
        assertTrue(ActivityStore.merge(plain, hiding = pin).pinned)
        assertFalse(ActivityStore.merge(plain, hiding = plain).pinned)
    }

    @Test fun testPinIndexRoundTrip() {
        val a = item("""{"id":"1","title":"t","pinned":0,"updated_at":1800000000}""")
        assertTrue(a.pinned)
        assertEquals(0, a.pinIndex)
        val json = VisorJSON.v1Encoder.encode(a).decodeToString()
        assertTrue("\"pinned\":0" in json, json)
        assertEquals(a, item(json))
        assertNull(item("""{"id":"1","title":"t","pinned":true}""").pinIndex)
        for (bad in listOf("-1", "1.5", "\"2\"")) assertFalse(item("""{"id":"1","title":"t","pinned":$bad}""").pinned, bad)
        val b = a.withPinned(false)
        assertNull(b.pinIndex)
        assertTrue(b.withPinIndex(3).pinned)
    }

    @Test fun testPinnedDoesNotChangeExpiry() {
        var now = Instant.ofEpochSecond(1_800_000_000)
        val store = ActivityStore(origin = "here", now = { now })
        store.upsert(listOf(ActivityItem(id = "p", source = "s", title = "t", state = S.done, updatedAt = now).withPinned(true)), defaultSource = "push")
        assertEquals(1, store.visible(ActivitySort.status).size)
        now = now.plusSeconds(store.finishedTTL.toLong() + 1)
        assertTrue(store.visible(ActivitySort.status).isEmpty())
    }

    @Test fun testPinnedRoundTrip() {
        val a = item("""{"id":"1","title":"t","pinned":true,"updated_at":1800000000}""")
        assertTrue(a.pinned)
        assertEquals(true, encoded(a)["pinned"].boolValue)
        assertEquals(a, VisorJSON.decodeItem(VisorJSON.v1Encoder.encode(a)))
        // The legacy `GET /v1/items` shape is as before v1.
        assertNull(encoded(a, VisorJSON.encoder)["pinned"])
    }

    @Test fun testPinnedFalseIsAbsent() {
        for (json in listOf("""{"id":"1","title":"t","pinned":false}""", """{"id":"1","title":"t"}""", """{"id":"1","title":"t","pinned":"yes"}""")) {
            val a = item(json)
            assertFalse(a.pinned, json)
            assertNull(encoded(a)["pinned"], json)
        }
    }

    @Test fun testPinnedAndRefsSurviveStoreFeedAndRelay() {
        val store = ActivityStore(origin = "here")
        store.upsert(
            listOf(item("""{"id":"1","title":"t","pinned":true,"refs":[{"source":"s","id":"2"},{"origin":"m","source":"s","id":"3"}]}""")),
            defaultSource = "push",
        )
        val first = ActivityFeed(store).use { parsed(it.snapshot().body)["items"].list[0] }
        assertEquals(true, first["pinned"].boolValue)
        assertEquals(2, first["refs"].list.size)
        // A relay reads the snapshot into another store and serves it again.
        val other = ActivityStore(origin = "relay")
        other.replacePath("remote:here", with = VisorJSON.decodeItems(first.encoded()))
        val shown = other.visible(ActivitySort.recency)[0]
        assertTrue(shown.pinned)
        assertEquals(listOf(Ref(source = "s", id = "2"), Ref(origin = "m", source = "s", id = "3")), shown.refs)
    }

    // refs

    @Test fun testRefsValidation() {
        val a = item(
            """
            {"id":"1","title":"t","refs":[
              {"source":"s","id":"a","extra":1},
              {"origin":"m","source":"s","id":"b"},
              {"origin":7,"source":"s","id":"c"},
              {"source":"s"}, {"id":"x"}, {"source":1,"id":"y"}, {"source":"s","id":2},
              {"source":"","id":"z"}, "nope", 3, null
            ]}
            """,
        )
        assertEquals(listOf(Ref(source = "s", id = "a"), Ref(origin = "m", source = "s", id = "b"), Ref(source = "s", id = "c")), a.refs)
        val out = encoded(a)["refs"].list
        assertEquals(3, out.size)
        assertEquals(setOf("source", "id"), (out[0] as JSONValue.object_).value.keys, "unknown ref fields are not kept")
        assertEquals("m", out[1]["origin"]?.stringValue)
    }

    @Test fun testRefsDroppedWhenNoneValid() {
        for (refs in listOf("""[{"source":"s"}]""", "[]", "\"x\"", """{"source":"s","id":"a"}""")) {
            val a = item("""{"id":"1","title":"t","refs":$refs}""")
            assertNull(a.refs, refs)
            assertNull(encoded(a)["refs"], refs)
        }
    }

    @Test fun testRefsCapAndRoundTrip() {
        val many = (0 until 150).joinToString(",") { """{"source":"s","id":"$it"}""" }
        val a = item("""{"id":"1","title":"t","updated_at":1800000000,"refs":[{"bad":1},$many]}""")
        assertEquals(ActivityItem.maxRefs, a.refs?.size)
        assertEquals("0", a.refs?.first()?.id)
        assertEquals("99", a.refs?.last()?.id)
        assertEquals(a, VisorJSON.decodeItem(VisorJSON.v1Encoder.encode(a)))
        assertNull(encoded(a, VisorJSON.encoder)["refs"], "legacy shape is as before v1")
    }

    @Test fun testRefsHaveNoStateEffect() {
        val store = ActivityStore(origin = "here")
        store.upsert(
            listOf(
                item("""{"id":"1","title":"t","state":"idle","refs":[{"source":"push","id":"2"}]}"""),
                item("""{"id":"2","title":"u","state":"needs_input"}"""),
            ),
            defaultSource = "push",
        )
        val shown = store.visible(ActivitySort.status)
        assertEquals(listOf("2", "1"), shown.map { it.id })
        assertEquals(S.idle, shown.first { it.id == "1" }.state)
    }
}
