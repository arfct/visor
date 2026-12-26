package com.artifact.visor.core

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotEquals
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.time.Instant
import java.time.ZoneId
import java.util.Locale
import com.artifact.visor.core.ActivityItem.Reason as R
import com.artifact.visor.core.ActivityItem.State as S

/**
 * Source feedback: new reasons, `resume_at`, `children`, `private`, push lifetime from receipt,
 * per-source status, and no upsert for an unchanged item. Where the Swift tests go through the
 * push server's routes, these call the store as the routes do.
 */
class SourceFeedbackTests {
    private fun item(json: String): ActivityItem = VisorJSON.decodeItem(json.toByteArray())
    private fun encoded(i: ActivityItem): JSONValue = parsed(VisorJSON.v1Encoder.encode(i))
    private fun reasoned(s: S, r: String) = ActivityItem(id = "a", source = "s", title = "t", state = s, reason = r)

    // Reasons

    @Test fun testNewReasonStatePairs() {
        val valid = listOf(
            R.external to S.idle, R.snoozed to S.idle, R.delegated to S.running, R.error to S.waiting, R.error to S.blocked,
            R.error to S.failed, R.starting to S.running, R.starting to S.queued,
        )
        for ((r, s) in valid) {
            val name = "${r.rawValue} with ${s.rawValue}"
            assertEquals(r, reasoned(s, r.rawValue).knownReason, name)
            assertNotNull(StateLook(s, r).symbol, name)
            assertFalse(StateLook.phrases[r].isNullOrEmpty(), name)
        }
        assertEquals(setOf(S.idle), R.external.validStates)
        assertEquals(setOf(S.idle), R.snoozed.validStates)
        assertEquals(setOf(S.running), R.delegated.validStates)
        assertEquals(setOf(S.blocked, S.failed, S.waiting), R.error.validStates)
        assertEquals(setOf(S.queued, S.running), R.starting.validStates)
        val invalid = listOf(
            R.external to S.running, R.snoozed to S.waiting, R.delegated to S.idle, R.error to S.needsInput, R.error to S.done,
            R.starting to S.waiting,
        )
        for ((r, s) in invalid) assertNull(reasoned(s, r.rawValue).knownReason, "${r.rawValue} with ${s.rawValue}")
        // Each new pair has its own symbol, not the state's default.
        assertEquals("moon.zzz", StateLook(S.idle, R.snoozed).symbol)
        assertEquals("arrow.up.forward.square", StateLook(S.idle, R.external).symbol)
        assertEquals("arrow.triangle.branch", StateLook(S.running, R.delegated).symbol)
        assertEquals("exclamationmark.circle", StateLook(S.waiting, R.error).symbol)
        assertEquals("circle.dotted", StateLook(S.running, R.starting).symbol)
        assertEquals("Snoozed", StateLook.line(reasoned(S.idle, "snoozed")))
        // A queued item downgraded to running keeps `starting` valid either way.
        assertEquals(R.starting, reasoned(S.running, "starting").knownReason)
    }

    // resume_at

    @Test fun testResumeAtRoundTrips() {
        val a = item("""{"id":"1","title":"t","state":"idle","reason":"snoozed","updated_at":1800000000,"resume_at":1800003600}""")
        assertEquals(Instant.ofEpochSecond(1_800_003_600), a.resumeAt)
        val b = item("""{"id":"1","title":"t","resume_at":"2027-01-15T14:30:00Z"}""")
        assertEquals(Instant.parse("2027-01-15T14:30:00Z"), b.resumeAt)
        assertEquals(1_800_003_600.0, encoded(a)["resume_at"]?.numberValue)
        assertEquals(a, VisorJSON.decodeItem(VisorJSON.v1Encoder.encode(a)))
        assertNull(item("""{"id":"1","title":"t","resume_at":"soon"}""").resumeAt, "an unreadable time is dropped")
        assertNull(encoded(item("""{"id":"1","title":"t"}"""))["resume_at"])
    }

    @Test fun testResumeAtInTheRow() {
        val utc = ZoneId.of("UTC")
        val gb = Locale.UK
        val now = Instant.parse("2027-01-15T12:00:00Z")
        val i = reasoned(S.blocked, "rate_limit").copy(project = "visor", resumeAt = Instant.parse("2027-01-15T14:30:00Z"))
        fun until(i: ActivityItem) = RowText.until(i, now, gb, utc)
        assertEquals(listOf("visor", "Rate limited", "until 14:30"), RowText(i, now = now, locale = gb, timeZone = utc).parts)
        for (r in listOf("scheduled", "snoozed", "paused", "external")) {
            assertEquals("until 14:30", until(reasoned(S.idle, r).copy(resumeAt = i.resumeAt)), r)
        }
        assertNull(until(reasoned(S.failed, "timeout").copy(resumeAt = i.resumeAt)), "not a resuming reason")
        assertNull(until(i.copy(resumeAt = now.minusSeconds(60))), "already past")
        assertEquals("until Sat 12:00", until(i.copy(resumeAt = now.plusSeconds(86400))))
    }

    // children

    @Test fun testChildrenAreValidated() {
        val a = item(
            """{"id":"1","title":"t","updated_at":1800000000,"children":{"running":2,"done":0,"needs_input":1,"bogus":3,"failed":-1,"idle":1.5,"queued":"2","blocked":true}}""",
        )
        assertEquals(mapOf("running" to 2, "done" to 0, "needs_input" to 1), a.children)
        assertNull(item("""{"id":"1","title":"t","children":{"nope":1}}""").children)
        assertNull(item("""{"id":"1","title":"t","children":[1,2]}""").children)
        val out = (encoded(a)["children"] as JSONValue.object_).value.mapValues { it.value.numberValue }
        assertEquals(mapOf("running" to 2.0, "done" to 0.0, "needs_input" to 1.0), out)
        assertEquals(a, VisorJSON.decodeItem(VisorJSON.v1Encoder.encode(a)))
    }

    // private

    @Test fun testPrivateIsRedactedInTheRow() {
        val a = item(
            """{"id":"1","title":"Offer letter","detail":"editing offer.md","ask":"Salary band?","summary":["x"],"project":"hiring","state":"needs_input","reason":"question","private":true,"url":"https://x"}""",
        )
        assertTrue(a.isPrivate)
        val hidden = RowText(a)
        assertTrue(hidden.redacted)
        assertEquals(RowText.privateTitle, hidden.title)
        assertEquals(listOf("hiring", "Has a question"), hidden.parts)
        val words = (listOf(hidden.title) + hidden.parts + hidden.tooltip).joinToString(" ")
        for (secret in listOf("Offer", "offer.md", "Salary", "https://x")) assertFalse(secret in words, secret)
        val shown = RowText(a, revealed = true)
        assertFalse(shown.redacted)
        assertEquals("Offer letter", shown.title)
        assertEquals(listOf("hiring", "Salary band?"), shown.parts)
        // Passed through when true, absent otherwise; `"private": false` is not private.
        assertEquals(true, encoded(a)["private"].boolValue)
        val b = item("""{"id":"1","title":"t","private":false}""")
        assertFalse(b.isPrivate)
        assertFalse(RowText(b).redacted)
        assertNull(encoded(b)["private"])
    }

    // Push lifetime

    @Test fun testPushedItemsAgeFromReceipt() {
        var clock = Instant.ofEpochSecond(1_800_000_000)
        fun hours(n: Long) { clock = clock.plusSeconds(n * 3600) }
        val store = ActivityStore(origin = "m", now = { clock })
        val old = clock.epochSecond - 7 * 3600 // older than the 6-hour stale limit
        val body = listOf(item("""{"id":"1","title":"t","state":"running","updated_at":$old}"""))
        fun push() = store.upsert(body, defaultSource = "ci", pushed = true)
        fun ids() = store.visible().map { it.id }
        push()
        assertEquals(listOf("1"), ids(), "a push is alive from receipt despite an old updated_at")
        assertEquals(Instant.ofEpochSecond(old), store.visible().first().updatedAt, "updated_at keeps its value")
        hours(5)
        push()
        hours(5)
        assertEquals(listOf("1"), ids(), "the unchanged re-push restarted its life")
        hours(2)
        assertTrue(ids().isEmpty(), "6 hours after the last receipt it is gone")
        push()
        assertEquals(listOf("1"), ids(), "and an unchanged push brings it back")

        // A ttl counts from receipt too; local providers and remote items still use updated_at.
        store.replace(source = "ttl", with = listOf(item("""{"id":"2","title":"t","state":"running","updated_at":$old,"ttl":60}""")), pushed = true)
        assertTrue("2" in ids())
        clock = clock.plusSeconds(61)
        assertFalse("2" in ids())
        val provider = ActivityItem(id = "p", source = "prov", title = "t", state = S.running, updatedAt = clock.minusSeconds(7 * 3600))
        store.upsert(listOf(provider), defaultSource = "prov")
        assertFalse("p" in ids(), "a provider's item ages from updated_at")
        assertNull(store.receivedAt("m/prov/p"))
        assertNotNull(store.receivedAt("m/ci/1"))
        store.remove(source = "ci")
        assertNull(store.receivedAt("m/ci/1"), "receipt times go with their items")
    }

    // Source status

    /** The feed's half: Swift's test also checks the status route's validation and what clears a failure. */
    @Test fun testSourceStatusInSnapshot() {
        val store = ActivityStore(origin = "m")
        ActivityFeed(store).use { feed ->
            fun put(health: SourceStatus.Health, error: String? = null) = store.setStatus(SourceStatus("gh", health, error, kind = "push"))
            fun gh() = parsed(feed.snapshot().body)["origins"].list[0]["sources"].list.first { it["id"]?.stringValue == "gh" }
            store.upsert(listOf(item("""{"id":"1","title":"t"}""")), defaultSource = "gh", pushed = true)
            val etag = feed.snapshot().etag
            put(SourceStatus.Health.unavailable, "token expired")
            assertNotEquals(etag, feed.snapshot().etag, "a status change moves the ETag")
            assertEquals(false, gh()["ok"].boolValue)
            assertEquals("token expired", gh()["error"]?.stringValue)
            assertEquals(listOf("1"), store.visible().map { it.id }, "items are kept")
            put(SourceStatus.Health.ok)
            assertEquals(true, gh()["ok"].boolValue)
            assertNull(gh()["error"])
            put(SourceStatus.Health.unavailable)
            assertEquals(false, gh()["ok"].boolValue)
            assertNull(gh()["error"])
        }
    }

    // Identical upserts

    @Test fun testUnchangedPushIsNotUpsertedAgain() {
        var clock = Instant.ofEpochSecond(1_800_000_000)
        val store = ActivityStore(origin = "m", now = { clock })
        ActivityFeed(store).use { feed ->
            val start = feed.cursor
            var told = 0
            store.observe { told += 1 }
            fun push(title: String = "t") =
                store.upsert(listOf(item("""{"id":"1","title":"$title","state":"running","updated_at":1800000000}""")), defaultSource = "ci", pushed = true)

            /** The upserts a stream resuming from the start is sent. */
            fun upserts(): Int {
                val text = StringBuilder()
                feed.subscribe(start, ActivityFeed.Subscriber(write = { text.append(it.decodeToString()); true }, close = {}, scope = "all"))
                return text.split("event: upsert").size - 1
            }
            push()
            feed.snapshot()
            assertEquals(1, upserts())
            val first = store.receivedAt("m/ci/1")!!
            val cursor = feed.cursor
            clock = clock.plusSeconds(120)
            push()
            feed.snapshot()
            assertEquals(cursor, feed.cursor, "no event for an unchanged item")
            assertEquals(1, upserts(), "an unchanged item is not sent again")
            assertEquals(first.plusSeconds(120), store.receivedAt("m/ci/1"), "but its receipt is refreshed")
            // A streamed upsert of an unchanged item is quiet too.
            fun stream() = store.upsert(
                listOf(ActivityItem(id = "r", source = "ci", title = "R", state = S.running, updatedAt = clock, origin = "e")),
                defaultSource = "", path = "remote:e",
            )
            stream()
            val n = told
            assertEquals(2, n)
            stream()
            assertEquals(n, told)
            // A change is sent.
            push()
            push("t2")
            feed.snapshot()
            assertEquals(2, upserts())
        }
    }

    @Test fun testAbsentAndDisabledProvidersAreNotListed() {
        fun listed(h: SourceStatus.Health, kind: String?) = SourceStatus(id = "paseo", health = h, kind = kind).listed
        assertFalse(listed(SourceStatus.Health.disabled, "provider"), "paseo off by default")
        assertFalse(listed(SourceStatus.Health.absent, "provider"), "tool not installed")
        assertTrue(listed(SourceStatus.Health.ok, "provider"))
        assertTrue(listed(SourceStatus.Health.unavailable, "provider"), "a provider in error stays visible")
        assertTrue(listed(SourceStatus.Health.disabled, "activity"))
    }

    // Filters and rows

    private fun plain(id: String, state: S = S.running, kind: String? = null, people: List<String>? = null, pinned: Boolean = false) =
        ActivityItem(id = id, source = "t", title = id, state = state, kind = kind, people = people).withPinned(pinned)

    private fun ActivityFilter.ids(items: List<ActivityItem>) = apply(items).map { it.id }

    @Test fun testFilterHidesCompletedByDefault() {
        val items = listOf(
            plain("a"), plain("b", S.done), plain("c", S.cancelled), plain("d", S.failed), plain("e", S.idle), plain("f", S.done, pinned = true),
        )
        assertEquals(listOf("a", "d", "e", "f"), ActivityFilter().ids(items))
        assertEquals(listOf("a", "b", "c", "d", "e", "f"), ActivityFilter(hideCompleted = false).ids(items))
    }

    @Test fun testRowLeadNamesTheAppAndAnotherMachine() {
        val desk = ActivityItem(
            id = "1", source = "claude-code", title = "Test session questions", project = "alchemy", state = S.waiting, tool = "claude-desktop",
        )
        assertEquals("Claude desktop on Magritte", RowText(desk, elsewhere = "Magritte").parts.first())
        assertEquals(listOf("Claude desktop", "alchemy"), RowText(desk).parts.take(2))
        assertEquals("Claude Code", RowText(desk.copy(tool = "claude-code")).parts.first())
        val chat = ActivityItem(id = "2", source = "hermes", title = "t", state = S.waiting, tool = "hermes")
        assertEquals("on Magritte", RowText(chat, elsewhere = "Magritte").parts.first())
        assertNull(RowText.lead(chat, elsewhere = null))
        val issue = ActivityItem(id = "3", source = "github", title = "t", state = S.waiting, tool = "github")
        assertNull(RowText.lead(issue, elsewhere = "Magritte"), "GitHub belongs to no machine")
    }

    @Test fun testStoreNamesOtherOriginsOnly() {
        val store = ActivityStore(origin = "hg")
        store.setOriginName("Magritte", "magritte")
        fun elsewhere(origin: String) = store.elsewhere(ActivityItem(id = "1", source = "s", title = "t", state = S.idle, origin = origin))
        assertEquals("Magritte", elsewhere("magritte"))
        assertEquals("Delvaux", elsewhere("delvaux"))
        assertNull(elsewhere("hg"))
    }

    @Test fun testFilterToAPersonKeepsTheirItemsAndPinnedOnes() {
        val items = listOf(
            plain("a", people = listOf("ana", "ben")), plain("b", people = listOf("ben")), plain("c"), plain("d", people = listOf("cy"), pinned = true),
        )
        assertEquals(listOf("a", "d"), ActivityFilter(person = "ana").ids(items))
        assertEquals(listOf("a", "b", "d"), ActivityFilter(person = "ben").ids(items))
        assertEquals(listOf("a", "b", "c", "d"), ActivityFilter().ids(items))
        val dir = ActivityDirectory(
            people = mapOf(
                "ana" to ActivityDirectory.Person(name = "Ana"), "bot" to ActivityDirectory.Person(name = "Aardvark", agent = true),
                "ben" to ActivityDirectory.Person(name = ""),
            ),
        )
        val people = ActivityFilter.people(items + plain("e", people = listOf("bot", "ana")), dir)
        assertEquals(listOf("ana", "ben", "cy", "bot"), people.map { it.id }, "people before agents, then by name, once each")
        assertEquals(listOf("Ana", "ben", "cy", "Aardvark"), people.map { it.name }, "an empty or missing name shows the id")
    }

    @Test fun testUsersAreThePeopleTheDirectoryNames() {
        val dir = ActivityDirectory(
            people = mapOf(
                "ana" to ActivityDirectory.Person(name = "Ana"), "ben" to ActivityDirectory.Person(name = "Ben"),
                "bot" to ActivityDirectory.Person(name = "Bot", agent = true),
            ),
        )
        val items = listOf(plain("a", people = listOf("ana", "bot", "CVE-1", "ben")))
        assertEquals(listOf("ana", "ben"), ActivityFilter.users(items, dir).map { it.id })
    }

    @Test fun testFilterHidesBackgroundTasksUnlessTheyNeedSomeone() {
        val items = listOf(
            plain("job", S.idle, "job"), plain("sub", S.running, "subagent"), plain("del", S.running, "delegation"),
            plain("proc", S.running, "process"), plain("asks", S.needsInput, "subagent"), plain("broke", S.failed, "job"),
            plain("pin", S.idle, "job", pinned = true), plain("chat", S.running, "conversation"), plain("session", S.idle, "session"),
            plain("none", S.running),
        )
        val shown = listOf("asks", "broke", "pin", "chat", "session", "none")
        assertEquals(shown, ActivityFilter().ids(items))
        assertEquals(shown, items.filter(ActivityFilter()::lights).map { it.id }, "nor do they light the strip")
        assertEquals(items.size, ActivityFilter(showBackground = true).apply(items).size)
        assertTrue(ActivityFilter().lights(plain("run", S.running, "run")), "a CI run stays on the strip")
    }

    @Test fun testFilterHidesCIByDefault() {
        val run = ActivityItem(id = "run", source = "github", title = "CI", state = S.running, kind = "run")
        val ci = ActivityItem(id = "ci", source = "ci", title = "Run the test suite", state = S.queued)
        val pinned = run.copy(id = "pinned").withPinned(true)
        val pr = ActivityItem(id = "pr", source = "github", title = "t", state = S.blocked, kind = "pr")
        val items = listOf(run, ci, pinned, pr)
        assertEquals(listOf("pinned", "pr"), ActivityFilter().ids(items))
        assertEquals(listOf("run", "ci", "pinned", "pr"), ActivityFilter(showCI = true).ids(items))
    }

    /** From the Swift DesktopStateTests. */
    @Test fun testUnreadEncodesOnlyWhenTrue() {
        val item = ActivityItem(id = "x", source = "claude-code", title = "t", state = S.waiting, updatedAt = Instant.ofEpochSecond(1_800_000_000))
        assertFalse("unread" in VisorJSON.v1Encoder.encode(item).decodeToString())
        val data = VisorJSON.v1Encoder.encode(item.copy(unread = true))
        assertTrue("\"unread\":true" in data.decodeToString())
        assertTrue(VisorJSON.decodeItem(data).unread)
        assertFalse(item("""{"id":"x","title":"t","state":"waiting","unread":"yes"}""").unread, "a non-boolean is ignored")
    }
}
