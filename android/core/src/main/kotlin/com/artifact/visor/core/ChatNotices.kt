package com.artifact.visor.core

import java.time.Instant

/** A chat that just finished its work or started asking for a person, for a notice. */
data class ChatNotice(val item: ActivityItem, val change: Change) {
    enum class Change {
        /** The chat's turn ended (`waiting`) or the session ended (`done`) after it was working. */
        done,

        /** The chat asks a person for something (`needs_input`, `user_action`). */
        input;

        val rawValue: String get() = name
    }

    /** The line under the title: the question when the chat asked one, else the change. */
    val line: String
        get() = when (change) {
            Change.done -> if (item.state == ActivityItem.State.done) "Ended" else "Done"
            Change.input ->
                item.ask?.trimWhitespacesAndNewlines()?.takeIf { it.isNotEmpty() && !item.isPrivate } ?: "Needs input"
        }
}

/**
 * Watches the store's items and reports chats that move into a done or input state. The first look
 * only records what is there, so items already finished or asking at launch say nothing. An item
 * seen for the first time later counts only when its state is newer than [freshFor], so a source
 * that connects late doesn't announce everything it already held.
 *
 * Not thread-safe: call [changes] from one thread at a time.
 */
class ChatNotices(private val now: () -> Instant = ::currentDate) {
    private var last: Map<String, ActivityItem.State> = emptyMap()
    private var primed = false

    /** The notices for [items], the store's visible items now, against the last call. */
    fun changes(items: List<ActivityItem>): List<ChatNotice> {
        val seen = HashMap<String, ActivityItem.State>()
        val out = ArrayList<ChatNotice>()
        val t = now()
        for (item in items) {
            if (!isChat(item)) continue
            seen[item.key] = item.state
            if (!primed) continue
            val previous = last[item.key]
            if (previous == item.state) continue
            if (previous == null && t.timeIntervalSince(item.stateSince ?: item.updatedAt) > freshFor) continue
            change(previous, item)?.let { out.add(ChatNotice(item, it)) }
        }
        last = seen
        primed = true
        return out
    }

    companion object {
        /** Seconds. */
        const val freshFor = 60.0

        private val asking = setOf(ActivityItem.State.needsInput, ActivityItem.State.userAction)

        /**
         * Whether [item] is a chat: a conversation or session, or an item with no kind that isn't
         * CI. Subagents, jobs, runs, PRs and the like are not.
         */
        fun isChat(item: ActivityItem): Boolean =
            item.kind?.let { it == "conversation" || it == "session" } ?: !ActivityFilter.isCI(item)

        /** The change [to] makes coming from [from] (null when the item is new), if any. */
        fun change(from: ActivityItem.State?, to: ActivityItem): ChatNotice.Change? {
            val s = to.state
            if (s in asking) return if (from in asking) null else ChatNotice.Change.input
            // A turn that ended after work, not one a person stopped.
            val ended = s == ActivityItem.State.waiting || s == ActivityItem.State.done
            val worked = from == ActivityItem.State.running || from == ActivityItem.State.queued
            return if (ended && worked && to.reason != ActivityItem.Reason.interrupted.rawValue) ChatNotice.Change.done else null
        }
    }
}
