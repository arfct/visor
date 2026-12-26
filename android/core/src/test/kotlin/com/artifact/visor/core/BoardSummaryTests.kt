package com.artifact.visor.core

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.time.Instant
import com.artifact.visor.core.ActivityItem.State as S

class BoardSummaryTests {
    private val t = Instant.ofEpochSecond(1_798_225_200)

    private fun item(id: String, s: S, reason: String? = null, ago: Double = 0.0) = ActivityItem(
        id = id, source = "s", title = "Title $id", state = s, updatedAt = t.addingTimeInterval(-ago), reason = reason, stateSince = t,
    )

    @Test fun testCountsLightsAndLead() {
        val ask = item("ask", S.needsInput, reason = "question", ago = 90.0).copy(ask = "Which one?")
        val b = BoardSummary(listOf(item("a", S.running), item("b", S.running), item("c", S.queued), item("d", S.idle), ask))
        assertEquals(3, b.working)
        assertEquals(1, b.needs)
        assertEquals(listOf("amber", "white", "white", "green"), b.lights)
        assertEquals(listOf("attention", "working", "working", "faint"), b.beats)
        assertEquals(listOf(StateLook.flashing, StateLook.marquee, StateLook.marquee, StateLook.LED.steady(0.4)), b.leds.map { it.led })
        assertEquals("Title ask", b.title)
        assertEquals("Which one?", b.line)
        assertEquals("questionmark", b.symbol)
        assertEquals(1_798_225_200.0, b.since)
        assertEquals("1 needs you", b.headline)
    }

    @Test fun testPrivateItemKeepsItsWords() {
        val p = item("p", S.needsInput, reason = "permission").copy(isPrivate = true, ask = "Salary band?", detail = "offer.md")
        val json = BoardSummary(listOf(p)).toJSON().encodedString()
        assertTrue("Private session" in json)
        assertTrue("Needs permission" in json)
        for (word in listOf("Salary", "offer", "Title p")) assertFalse(word in json, word)
    }

    @Test fun testTheNewestStateLeads() {
        val old = item("old", S.running).copy(stateSince = t.addingTimeInterval(-600.0))
        val new = item("new", S.running, ago = 60.0).copy(stateSince = t.addingTimeInterval(-60.0))
        assertEquals("Title new", BoardSummary(listOf(old, new)).title)
    }

    @Test fun testQuietBoardAndLimits() {
        assertTrue(BoardSummary(listOf(item("d", S.idle), item("e", S.waiting))).isQuiet)
        assertNull(BoardSummary(emptyList<ActivityItem>()).title)
        assertEquals(BoardSummary.maxLights, BoardSummary((0 until 40).map { item("$it", S.running) }).lights.size)
        assertEquals(BoardSummary.maxText, BoardSummary(listOf(item("l", S.running).copy(title = "x".repeat(200)))).title?.length)
    }

    /** The push contract's example, as the relay sends it. */
    @Test fun testDecodesThePushedState() {
        val json = """{"working": 3, "needs": 1, "lights": ["amber", "white"], "title": "Fix it", "line": null, "tone": "amber", "symbol": "ellipsis.bubble", "since": 1798225200}"""
        val b = BoardSummary.fromJSON(parsed(json.toByteArray()))!!
        assertEquals(listOf(StateLook.Tone.amber, StateLook.Tone.white), b.lightTones)
        assertEquals(1_798_225_200.0, b.since)
        assertEquals(listOf(StateLook.LED.steady(1.0), StateLook.marquee), b.leds.map { it.led }, "without beats")
        // Not in the Swift suite, whose Codable is synthesized: what is written reads back, and a missing count doesn't.
        assertEquals(b, BoardSummary.fromJSON(b.toJSON()))
        assertNull(BoardSummary.fromJSON(parsed("""{"needs": 1, "lights": []}""".toByteArray())))
    }

    /** The relay names an LED for every lit state; the names must read back as the same LED. */
    @Test fun testEveryLitStatesBeatReadsBack() {
        for (state in S.allCases) {
            val led = StateLook(state, null).led
            assertEquals(if (led.isLit) led else null, led.name?.let { StateLook.LED(it) }, state.rawValue)
        }
    }
}
