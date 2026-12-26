package com.artifact.visor.core

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Test
import java.time.Instant
import com.artifact.visor.core.ActivityItem.State as S

class ChatNoticesTests {
    private val t0 = Instant.ofEpochSecond(1_800_000_000)
    private val nothing = emptyList<ChatNotice>()

    private fun notices() = ChatNotices(now = { t0 })

    private fun chat(id: String, state: S, kind: String? = "session", reason: String? = null, ask: String? = null, at: Instant = t0) =
        ActivityItem(id = id, source = "claude-code", title = "Chat $id", state = state, updatedAt = at, kind = kind, reason = reason, ask = ask)

    @Test fun testTheFirstLookOnlyRecords() {
        val n = notices()
        assertEquals(nothing, n.changes(listOf(chat("a", S.needsInput), chat("b", S.waiting))))
        assertEquals(nothing, n.changes(listOf(chat("a", S.needsInput), chat("b", S.waiting))))
    }

    @Test fun testAFinishedTurnIsDone() {
        val n = notices()
        n.changes(listOf(chat("a", S.running), chat("b", S.queued)))
        val out = n.changes(listOf(chat("a", S.waiting), chat("b", S.done)))
        assertEquals(listOf(ChatNotice.Change.done, ChatNotice.Change.done), out.map { it.change })
        assertEquals(listOf("Done", "Ended"), out.map { it.line })
    }

    @Test fun testAnInterruptedTurnOrAnIdleSessionSaysNothing() {
        val n = notices()
        n.changes(listOf(chat("a", S.running), chat("b", S.waiting)))
        assertEquals(nothing, n.changes(listOf(chat("a", S.waiting, reason = "interrupted"), chat("b", S.idle))))
    }

    @Test fun testAskingIsInputOnceWithTheQuestion() {
        val n = notices()
        n.changes(listOf(chat("a", S.running), chat("b", S.waiting)))
        val out = n.changes(listOf(chat("a", S.needsInput, reason = "permission", ask = "Run the tests?"), chat("b", S.userAction)))
        assertEquals(listOf(ChatNotice.Change.input, ChatNotice.Change.input), out.map { it.change })
        assertEquals(listOf("Run the tests?", "Needs input"), out.map { it.line })
        // Moving between the two asking states, or staying, is not a new ask.
        assertEquals(nothing, n.changes(listOf(chat("a", S.userAction), chat("b", S.userAction))))
    }

    @Test fun testAPrivateChatKeepsItsQuestion() {
        val n = notices()
        n.changes(listOf(chat("a", S.running)))
        val a = chat("a", S.needsInput, ask = "Delete the branch?").copy(isPrivate = true)
        assertEquals(listOf("Needs input"), n.changes(listOf(a)).map { it.line })
    }

    @Test fun testOnlyChatsCount() {
        val n = notices()
        val before = listOf(
            chat("sub", S.running, kind = "subagent"), chat("run", S.running, kind = "run"), chat("ci", S.running, kind = null).copy(source = "ci"),
            chat("board", S.running, kind = null), chat("conv", S.running, kind = "conversation"),
        )
        n.changes(before)
        assertEquals(listOf("board", "conv"), n.changes(before.map { it.copy(state = S.waiting) }).map { it.item.id })
    }

    @Test fun testANewItemCountsOnlyWhenFresh() {
        val n = notices()
        n.changes(emptyList())
        val old = chat("old", S.needsInput, at = t0.addingTimeInterval(-ChatNotices.freshFor - 1))
        val new = chat("new", S.needsInput, at = t0.addingTimeInterval(-5.0))
        assertEquals(listOf("new"), n.changes(listOf(old, new)).map { it.item.id })
    }

    @Test fun testAChatThatLeavesAndComesBackStartsOver() {
        val n = notices()
        n.changes(listOf(chat("a", S.running)))
        n.changes(emptyList())
        // Back without its old state: a turn's end isn't known, so only an ask would count.
        assertEquals(nothing, n.changes(listOf(chat("a", S.waiting))))
    }
}
