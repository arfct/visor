package com.artifact.visor.core

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotEquals
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.io.ByteArrayOutputStream
import java.time.Instant
import com.artifact.visor.core.ActivityItem.Reason as R
import com.artifact.visor.core.ActivityItem.State as S
import com.artifact.visor.core.StateLook.LED
import com.artifact.visor.core.StateLook.Tone

/** Protocol 3 as revised: nine states, reasons, `same_as` (plan 2026-12-05-state-reasons, V1). */
class StateModelTests {
    private fun item(state: S, reason: String? = null) = ActivityItem(id = "a", source = "s", title = "t", state = state, reason = reason)

    @Test fun testStateOrderAndClasses() {
        assertEquals(
            listOf(S.userAction, S.needsInput, S.blocked, S.running, S.queued, S.waiting, S.failed, S.cancelled, S.done, S.idle),
            S.allCases,
        )
        assertEquals(listOf(S.failed, S.cancelled, S.done), S.allCases.filter { it.isTerminal })
        assertEquals(listOf(S.userAction, S.needsInput, S.blocked, S.running, S.queued, S.waiting), S.allCases.filter { it.isActive })
        assertEquals(listOf(S.userAction, S.needsInput, S.blocked), S.allCases.filter { it.needsAttention })
        assertEquals(S.running, S.queued.legacy)
        assertEquals(S.done, S.cancelled.legacy)
        assertEquals(7, S.base.size)
    }

    @Test fun testEveryAlias() {
        val table = mapOf(
            "needs-input" to S.needsInput, "asking" to S.needsInput, "input_required" to S.needsInput, "input-required" to S.needsInput,
            "working" to S.running, "busy" to S.running, "in_progress" to S.running, "IN-PROGRESS" to S.running,
            "pending" to S.queued, "starting" to S.queued, "submitted" to S.queued,
            "ended" to S.done, "finished" to S.done, "completed" to S.done, "success" to S.done,
            "error" to S.failed, "crashed" to S.failed, "failure" to S.failed,
            "canceled" to S.cancelled, "aborted" to S.cancelled, "Cancelled" to S.cancelled,
            "queued" to S.queued, "needs_input" to S.needsInput, "something-new" to S.idle,
        )
        for ((raw, want) in table) assertEquals(want, S.parsing(raw), raw)
    }

    @Test fun testUserAction() {
        assertEquals(S.userAction, S.parsing("user-action"))
        assertEquals(S.userAction, S.parsing("user_action"))
        assertEquals(S.needsInput, S.userAction.downgraded(emptySet()))
        assertEquals(S.userAction, S.userAction.downgraded(setOf(S.userAction)))
        assertEquals(S.waiting, S.userAction.legacy)
        assertFalse(S.userAction in S.base)
        assertTrue(S.userAction in ActivityFeed.acceptedStates("queued,user_action"))
        val look = StateLook(S.userAction, null)
        assertEquals(Tone.purple, look.ledTone)
        assertEquals(Tone.purple, look.rowTone)
        assertEquals(LED.steady(1.0), look.led)
        assertEquals("flag", look.symbol)
        assertEquals(0, StateLook.ledRank(S.userAction))
        assertTrue(StateLook.ledRank(S.userAction) < StateLook.ledRank(S.needsInput))
    }

    @Test fun testDowngrade() {
        assertEquals(S.running, S.queued.downgraded(emptySet()))
        assertEquals(S.done, S.cancelled.downgraded(emptySet()))
        assertEquals(S.queued, S.queued.downgraded(setOf(S.queued)))
        assertEquals(S.done, S.cancelled.downgraded(setOf(S.queued)))
        for (s in S.base) assertEquals(s, s.downgraded(emptySet()))
    }

    @Test fun testKnownReasonRespectsTheTable() {
        assertEquals(R.rateLimit, item(S.blocked, "rate_limit").knownReason)
        assertNull(item(S.needsInput, "rate_limit").knownReason, "rate_limit is not valid with needs_input")
        assertNull(item(S.needsInput, "x-devin-out_of_credits").knownReason)
        assertTrue(R.isExtension("x-devin-out_of_credits"))
        assertFalse(R.isExtension("x-devin"))
        // A reason of an extended state is accepted with that state's fallback (3.2).
        assertEquals(R.starting, item(S.running, "starting").knownReason)
        assertEquals(R.superseded, item(S.done, "superseded").knownReason)
        assertNull(item(S.failed, "superseded").knownReason)
        for (r in R.allCases) assertFalse(r.validStates.isEmpty(), r.rawValue)
    }

    @Test fun testSetClearsReasonUnlessGiven() {
        val t0 = Instant.EPOCH
        val t1 = Instant.ofEpochSecond(10)
        var i = item(S.running).set(S.needsInput, reason = "permission", at = t0)
        assertEquals("permission", i.reason)
        assertEquals(t0, i.stateSince)
        i = i.set(S.running, at = t1)
        assertNull(i.reason)
        assertEquals(t1, i.stateSince)
        i = i.set(S.running, reason = "background", at = Instant.ofEpochSecond(20))
        assertEquals(t1, i.stateSince, "same state: state_since stays")
    }

    @Test fun testDecodesTheStatesFixture() {
        val obj = SharedFixture.json("snapshot-states.json")
        val items = VisorJSON.decodeItems(JSONValue.object_(mapOf("items" to obj["items"]!!)).encoded())
        assertEquals(10, items.size)
        val byID = items.associateBy { it.id }
        assertEquals(S.queued, byID["arfct/visor/run/1001"]?.state)
        val cancelled = byID["arfct/visor/run/1000"]!!
        assertEquals(S.cancelled, cancelled.state)
        assertEquals("superseded", cancelled.reason)
        assertEquals(R.superseded, cancelled.knownReason)
        val ext = byID["0198c2aa-1d7e-7b11-8f00-3c5d9e7a4b21"]!!
        assertEquals("x-codex-sandbox_denied", ext.reason)
        assertNull(ext.knownReason)
        val paseo = byID["7f3a1c9e-2b64-4d0a-9c1e-5a8e3b6d1f02"]!!
        assertEquals(ActivityItem.SameAs("claude-code", "2be20feb-545f-4cca-a6f5-4431e78368bb"), paseo.sameAs)
        assertEquals(R.starting, paseo.knownReason)
        assertEquals(R.scheduled, byID["job-nightly-digest"]?.knownReason)
        assertEquals(R.checks, byID["arfct/visor#7"]?.knownReason)
    }

    @Test fun testRoundTripKeepsUnknownReasonAndSameAs() {
        val item = decode("""{"id":"a","source":"s","title":"t","state":"blocked","reason":"made_up_reason","same_as":{"source":"codex","id":"u"},"updated_at":1}""")[0]
        assertNull(item.knownReason)
        val v1 = parsed(VisorJSON.v1Encoder.encode(item))
        assertEquals("made_up_reason", v1["reason"]?.stringValue)
        assertEquals("codex", v1["same_as"]?.get("source")?.stringValue)
        assertEquals(item, VisorJSON.decodeItem(VisorJSON.v1Encoder.encode(item)))
        val legacy = parsed(VisorJSON.encoder.encode(item))
        assertNull(legacy["reason"], "GET /v1/items omits reason")
        assertNull(legacy["same_as"])
    }

    @Test fun testEncoderFallsBackPerReader() {
        val i = ActivityItem(id = "q", source = "ci", title = "t", state = S.queued, updatedAt = Instant.EPOCH, reason = "starting")
        fun state(e: VisorJSON.Encoder) = parsed(e.encode(i)).let { it["state"]?.stringValue to it["reason"]?.stringValue }
        assertEquals("running", state(VisorJSON.v1Encoder(emptySet())).first)
        assertEquals("starting", state(VisorJSON.v1Encoder(emptySet())).second, "the reason is sent unchanged")
        assertEquals("queued", state(VisorJSON.v1Encoder(setOf(S.queued))).first)
        assertEquals("running", state(VisorJSON.encoder).first)
    }

    @Test fun testCancelledLeavesLikeDone() {
        var now = currentDate()
        val store = ActivityStore(origin = "m", now = { now })
        store.upsert(listOf(ActivityItem(id = "c", source = "x", title = "t", state = S.cancelled, updatedAt = now)), defaultSource = "x")
        assertEquals(1, store.visible().size)
        now = now.addingTimeInterval(31.0 * 60)
        assertEquals(0, store.visible().size)
    }

    @Test fun testStoreUpdateWithoutReasonClearsIt() {
        val store = ActivityStore(origin = "m")
        store.upsert(listOf(item(S.needsInput, "permission")), defaultSource = "x")
        store.upsert(listOf(item(S.running)), defaultSource = "x")
        assertNull(store.visible().single().reason)
    }
}

/** Negotiation of extended states (3.4; plan V2). */
class StateNegotiationTests {
    private fun states(body: ByteArray) = parsed(body)["items"].list.associate { it["id"]?.stringValue to it["state"]?.stringValue }

    /** The Swift test drives the push server's routes; this one calls the store and feed behind them. */
    @Test fun testPostQueuedThenSnapshotWithAndWithoutStates() {
        val store = ActivityStore(origin = "magritte")
        store.upsert(
            decode(
                """[{"id":"q","title":"Build","state":"queued","reason":"starting"},
                {"id":"c","title":"Old","state":"canceled","reason":"superseded","same_as":{"source":"gh","id":"1"}}]""",
            ),
            defaultSource = "ci",
        )
        assertEquals(listOf(S.queued, S.cancelled), store.visible().map { it.state })
        ActivityFeed(store).use { feed ->
            assertEquals(listOf("queued", "cancelled", "user_action"), feed.descriptor()["states"].list.map { it.stringValue })
            fun snapshot(states: String?) = feed.snapshot(accepting = ActivityFeed.acceptedStates(states))
            val base = snapshot(null)
            assertEquals(mapOf("q" to "running", "c" to "done"), states(base.body))
            assertEquals(mapOf("q" to "queued", "c" to "done"), states(snapshot("queued").body))
            val all = snapshot("queued,cancelled,running,bogus")
            assertEquals(mapOf("q" to "queued", "c" to "cancelled"), states(all.body))
            assertNotEquals(base.etag, all.etag, "each rendering has its own ETag")
            assertEquals(base.etag, snapshot(null).etag, "an unchanged board keeps its ETag, for a 304")

            // Reasons and same_as go to every client; the legacy encoding writes legacy states without them.
            val c = parsed(base.body)["items"].list.first { it["id"]?.stringValue == "c" }
            assertEquals("superseded", c["reason"]?.stringValue)
            assertNotNull(c["same_as"])
            val legacy = store.visible().map { VisorJSON.encoder.encode(it).decodeToString() }
            assertEquals(listOf("running", "done"), legacy.map { parsed(it.toByteArray())["state"]?.stringValue })
            assertFalse(legacy.any { "reason" in it })
        }
    }

    @Test fun testStreamDowngradesPerSubscriber() {
        val store = ActivityStore(origin = "m")
        ActivityFeed(store).use { feed ->
            class Sink {
                private val data = ByteArrayOutputStream()
                fun write(d: ByteArray): Boolean = synchronized(data) { data.write(d); true }
                val text: String get() = synchronized(data) { data.toString(Charsets.UTF_8) }
            }
            val base = Sink()
            val full = Sink()
            fun sub(sink: Sink, acc: Set<S>) = ActivityFeed.Subscriber(write = sink::write, close = {}, scope = "all", accepted = acc)
            feed.startWatching()
            assertNotNull(feed.subscribe(null, sub(base, emptySet())))
            assertNotNull(feed.subscribe(null, sub(full, setOf(S.queued, S.cancelled))))
            store.upsert(listOf(ActivityItem(id = "q", source = "ci", title = "t", state = S.queued)), defaultSource = "ci")
            waitUntil(3.0) { "event: upsert" in full.text && "event: upsert" in base.text }
            val b = base.text
            val f = full.text
            assertTrue("\"state\":\"queued\"" in f, f)
            assertTrue("event: upsert" in b)
            assertFalse("\"state\":\"queued\"" in b, b)
            assertTrue("\"state\":\"running\"" in b, b)
        }
    }

    @Test fun testClientAsksForEveryStateItKnows() {
        val store = ActivityStore()
        val cfg = VisorConfig.Source.activity(id = "b", url = "http://127.0.0.1:1")
        val src = ActivitySource(cfg, store)!!
        assertEquals("states=queued,cancelled,user_action", src.url("activity/v1/snapshot", src.scopeQuery).query)
        val local = ActivitySource(cfg.copy(scope = "local"), store)!!
        assertEquals("scope=local&states=queued,cancelled,user_action", local.url("activity/v1/events", local.scopeQuery).query)
    }
}

/** The display tables of V3 and `same_as` in the store (3.5). */
class StateLookTests {
    private data class Want(val led: LED, val ledTone: Tone, val rowTone: Tone, val symbol: String?)

    @Test fun testUnreadFlashesGreenWhereWaitingOrUnlit() {
        for (s in S.allCases) {
            val i = ActivityItem(id = "u", source = "s", title = "t", state = s)
            val read = StateLook(i)
            val unread = StateLook(i.copy(unread = true))
            if (read.led.isLit && s != S.waiting) {
                assertEquals(read.led, unread.led, "${s.rawValue}: a lit state keeps its own light")
                assertEquals(read.ledTone, unread.ledTone, s.rawValue)
            } else {
                assertEquals(StateLook.flashing, unread.led, s.rawValue)
                assertEquals(Tone.green, unread.ledTone, s.rawValue)
            }
            assertEquals(read.rowTone, unread.rowTone, "${s.rawValue}: unread changes no row colour (2.6)")
            assertEquals(read.symbol, unread.symbol, s.rawValue)
        }
        val q = ActivityItem(id = "q", source = "s", title = "t", state = S.needsInput, reason = "question", unread = true)
        assertEquals(Tone.amber, StateLook(q).ledTone, "a question pulses amber, read or not")
    }

    @Test fun testTonesComeFromEuclidAndOffIsHalfBlack() {
        fun natural(h: Euclid.Hue) = Euclid.color(h, Euclid.natural.getValue(h))
        assertEquals(Euclid.color(Euclid.Hue.blue, 600), Tone.blue.led)
        assertEquals(natural(Euclid.Hue.amber), Tone.amber.led)
        assertEquals(natural(Euclid.Hue.green), Tone.green.led)
        assertEquals(natural(Euclid.Hue.red), Tone.red.led)
        for (t in Tone.allCases) assertNotNull(Euclid.table[t.swatch.hue]?.get(t.swatch.led), t.rawValue)
        assertEquals(1.0, StateLook.shade(1.0))
        assertEquals(0.5, StateLook.shade(0.0))
        assertEquals(0.75, StateLook.shade(0.5))
        assertEquals(23, Euclid.Hue.allCases.size)
        assertEquals(19, Euclid.steps.size)
        // The Kotlin table is a copy: every hue has every step.
        for (h in Euclid.Hue.allCases) assertEquals(Euclid.steps, Euclid.table.getValue(h).keys.toList(), h.rawValue)
    }

    @Test fun testEveryStateHasALook() {
        val want = mapOf(
            S.needsInput to Want(LED.active(true), Tone.amber, Tone.amber, "ellipsis.bubble"),
            S.blocked to Want(LED.active(true), Tone.red, Tone.red, "exclamationmark.triangle"),
            S.running to Want(LED.active(false), Tone.white, Tone.green, null),
            S.queued to Want(LED.steady(0.4), Tone.green, Tone.greenDim, "clock"),
            S.waiting to Want(LED.steady(0.4), Tone.white, Tone.secondary, null),
            S.failed to Want(LED.steady(1.0), Tone.red, Tone.red, "xmark"),
            S.userAction to Want(LED.steady(1.0), Tone.purple, Tone.purple, "flag"),
            S.cancelled to Want(LED.none, Tone.tertiary, Tone.tertiary, "circle.slash"),
            S.done to Want(LED.none, Tone.tertiary, Tone.tertiary, "checkmark"),
            S.idle to Want(LED.none, Tone.tertiary, Tone.tertiary, null),
        )
        assertEquals(S.allCases.toSet(), want.keys)
        for ((s, w) in want) assertEquals(w, StateLook(s, null).let { Want(it.led, it.ledTone, it.rowTone, it.symbol) }, s.rawValue)
        // The notch's shadow takes the brightest light's peak.
        assertEquals(1.0, StateLook(S.running, null).led.peak)
        assertEquals(1.0, StateLook(S.needsInput, null).led.peak)
        assertEquals(0.4, StateLook(S.queued, null).led.peak)
        assertEquals(0.0, StateLook(S.idle, null).led.peak)
        assertEquals(
            listOf(S.userAction, S.needsInput, S.blocked, S.running, S.queued, S.waiting, S.failed),
            S.allCases.filter { StateLook(it, null).led.isLit },
        )
        assertEquals(
            listOf(S.needsInput, S.blocked, S.failed, S.running, S.queued),
            listOf(S.queued, S.running, S.failed, S.blocked, S.needsInput).sortedBy(StateLook::ledRank),
        )
    }

    @Test fun testReasonSymbolsAndTone() {
        val want = listOf(
            Triple(S.needsInput, R.permission, "lock"), Triple(S.needsInput, R.question, "questionmark"),
            Triple(S.needsInput, R.plan, "checklist"), Triple(S.needsInput, R.review, "eye"), Triple(S.needsInput, R.auth, "key"),
            Triple(S.blocked, R.checks, "xmark.circle"), Triple(S.blocked, R.rateLimit, "hourglass"), Triple(S.blocked, R.quota, "hourglass"),
            Triple(S.blocked, R.auth, "key"), Triple(S.blocked, R.offline, "wifi.slash"), Triple(S.blocked, R.conflict, "arrow.triangle.merge"),
            Triple(S.blocked, R.stalled, "pause"), Triple(S.blocked, R.budget, "gauge.with.dots.needle.67percent"),
            Triple(S.blocked, R.error, "exclamationmark.triangle"),
            Triple(S.running, R.background, "square.stack"), Triple(S.queued, R.starting, "circle.dotted"), Triple(S.queued, R.scheduled, "clock"),
            Triple(S.waiting, R.interrupted, "stop"), Triple(S.waiting, R.review, "eye"),
            Triple(S.failed, R.timeout, "clock.badge.exclamationmark"), Triple(S.failed, R.error, "xmark"),
            Triple(S.cancelled, R.superseded, "circle.slash"), Triple(S.done, R.skipped, "forward"),
            Triple(S.idle, R.scheduled, "calendar"), Triple(S.idle, R.paused, "pause"),
        )
        for ((s, r, sym) in want) {
            assertTrue(r.isValid(s), "$s $r")
            assertEquals(sym, StateLook(s, r).symbol, "$s $r")
        }
        // Every reason is drawn with every state it is valid with.
        for (r in R.allCases) for (s in r.validStates) assertNotNull(StateLook(s, r).ledTone)
        assertEquals(Tone.amber, StateLook(S.blocked, R.rateLimit).ledTone)
        assertEquals(Tone.amber, StateLook(S.blocked, R.rateLimit).rowTone)
        assertEquals(Tone.red, StateLook(S.blocked, R.quota).ledTone)
        assertEquals(Tone.red, StateLook(S.failed, R.rateLimit).ledTone)
    }

    @Test fun testPhrasesCoverEveryReasonAndYieldToAskAndDetail() {
        for (r in R.allCases) assertFalse(StateLook.phrases[r].isNullOrEmpty(), r.rawValue)
        var i = ActivityItem(id = "a", source = "s", title = "t", state = S.blocked, reason = "rate_limit")
        assertEquals("Rate limited", StateLook.line(i))
        i = i.copy(detail = "429 from api")
        assertEquals("429 from api", StateLook.line(i))
        i = i.copy(ask = "Retry?")
        assertEquals("Retry?", StateLook.line(i))
        i = ActivityItem(id = "a", source = "s", title = "t", state = S.queued, reason = "starting")
        assertEquals("Waiting for a runner", StateLook.line(i))
        i = i.copy(reason = "x-ci-whatever")
        assertNull(StateLook.line(i))
        assertEquals("clock", StateLook(i).symbol, "unknown reasons draw the state's symbol")
    }

    @Test fun testSameAsShowsOneRow() {
        val store = ActivityStore(origin = "m")
        val claude = ActivityItem(
            id = "sess", source = "claude-code", title = "Fix the build", state = S.needsInput,
            reason = "question", ask = "Which branch?", branch = "main", model = "opus",
        )
        store.upsert(listOf(claude), defaultSource = "claude-code")
        val paseo = ActivityItem(
            id = "agent", source = "paseo", title = "Fix the build (Paseo)", state = S.idle,
            sameAs = ActivityItem.SameAs("claude-code", "sess"), branch = "feature",
        )
        store.upsert(listOf(paseo), defaultSource = "paseo")

        var rows = store.visible()
        assertEquals(listOf("m/paseo/agent"), rows.map { it.key })
        val row = rows[0]
        assertEquals(S.needsInput, row.state, "the more urgent state wins")
        assertEquals("question", row.reason)
        assertEquals("Which branch?", row.ask)
        assertEquals("Fix the build (Paseo)", row.title)
        assertEquals("feature", row.branch, "the shown item's fields stay")
        assertEquals("opus", row.model, "absent fields come from the hidden item")

        // The Paseo item more urgent: its state, with no reason borrowed from the hidden item.
        store.upsert(listOf(claude.copy(state = S.waiting)), defaultSource = "claude-code")
        store.upsert(listOf(paseo.copy(state = S.running)), defaultSource = "paseo")
        rows = store.visible()
        assertEquals(listOf(S.running), rows.map { it.state })
        assertNull(rows[0].reason)
        assertNull(rows[0].ask)

        assertEquals(1, store.remove(source = "paseo", id = "agent"))
        assertEquals(listOf("m/claude-code/sess"), store.visible().map { it.key }, "removing the Paseo item restores the other")
    }

    @Test fun testSameAsNamingNothingOrAnotherOriginShowsBoth() {
        val store = ActivityStore(origin = "m")
        val p = ActivityItem(id = "agent", source = "paseo", title = "t", state = S.running, sameAs = ActivityItem.SameAs("codex", "missing"))
        store.upsert(listOf(p, ActivityItem(id = "x", source = "codex", title = "u", state = S.running)), defaultSource = "paseo")
        assertEquals(2, store.visible().size)
    }
}

/** A title's leading emoji, drawn as the icon of a row with none. */
class PrefixEmojiTests {
    @Test fun testLeadingEmoji() {
        assertEquals("🚀", RowText.prefixEmoji("🚀 Ship 1.2")?.emoji)
        assertEquals("Ship 1.2", RowText.prefixEmoji("🚀 Ship 1.2")?.rest)
        val pair = "\uD83D\uDC69\u200D\uD83D\uDCBB"
        assertEquals(pair, RowText.prefixEmoji("$pair  Pair on it")?.emoji, "a ZWJ sequence is one emoji")
        assertEquals("Pair on it", RowText.prefixEmoji("$pair  Pair on it")?.rest)
        assertEquals("\u2764\uFE0F", RowText.prefixEmoji("\u2764\uFE0F Thanks")?.emoji, "a text-default emoji with VS16")
        assertEquals("1\uFE0F\u20E3", RowText.prefixEmoji("1\uFE0F\u20E3 First")?.emoji)
        assertNull(RowText.prefixEmoji("1 First"), "a digit is not an emoji")
        assertNull(RowText.prefixEmoji("# Heading"))
        assertNull(RowText.prefixEmoji("🚀Ship"), "needs a space after")
        assertNull(RowText.prefixEmoji("🚀"), "needs a title after")
        assertNull(RowText.prefixEmoji("Ship 🚀"), "only a prefix")
        assertNull(RowText.prefixEmoji(""))
    }
}
