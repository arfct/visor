package com.artifact.visor

import com.artifact.visor.core.ActivityDirectory
import com.artifact.visor.core.ActivityIcon
import com.artifact.visor.core.ActivityItem
import com.artifact.visor.core.ActivityStore
import com.artifact.visor.core.currentDate

/** Sample items for pictures and tests (the `demo` extra at launch), after the iPhone's `Demo`. */
object Demo {
    fun seed(store: ActivityStore) {
        val now = currentDate()
        fun item(
            id: String, source: String, title: String, project: String, state: ActivityItem.State, ago: Long,
            reason: String? = null, ask: String? = null, detail: String? = null, unread: Boolean = false,
        ) = ActivityItem(
            id = id, source = source, title = title, detail = detail, project = project, state = state,
            url = "https://example.com/$id", updatedAt = now.minusSeconds(ago), origin = "studio", ask = ask,
            reason = reason, stateSince = now.minusSeconds(ago), unread = unread,
        )
        store.setOriginName("Studio", "studio")
        store.setDirectory(ActivityDirectory(
            projects = mapOf(
                "storefront" to ActivityDirectory.Project(symbol = ActivityIcon(hexagon, template = true, color = "#e8457a")),
                "mobile app" to ActivityDirectory.Project(symbol = ActivityIcon(hexagon, template = true, color = "#5b8def")),
            ),
            people = mapOf("ana" to ActivityDirectory.Person("Ana"), "ben" to ActivityDirectory.Person("Ben")),
        ), "demo")
        store.upsert(listOf(
            item("16", "claude-code", "Launch checklist", "storefront", ActivityItem.State.needsInput, 900, ask = "3 decisions pending").withPinned(true),
            item("15", "claude-code", "Draft the offer letter", "hiring", ActivityItem.State.running, 30, detail = "editing offer.md").copy(isPrivate = true, people = listOf("ana")),
            item("3", "ci", "Build the iPhone app", "mobile app", ActivityItem.State.running, 200).copy(progress = 0.62, color = "#00c8ff"),
            item("6", "claude-code", "Fix the checkout bug", "storefront", ActivityItem.State.needsInput, 20, reason = "permission", ask = "Allow it to run the tests?").copy(people = listOf("ana")),
            item("7", "github", "Add dark mode to settings", "mobile app", ActivityItem.State.blocked, 45, reason = "checks").copy(people = listOf("ben")),
            item("17", "cron", "📬 Send the weekly digest", "marketing", ActivityItem.State.waiting, 60, unread = true),
            item("1", "codex", "Translate the help center", "support", ActivityItem.State.running, 5, detail = "French, 40 of 120 pages"),
            item("2", "claude-code", "Update the pricing page", "website", ActivityItem.State.waiting, 90, detail = "waiting for approval"),
            item("5", "gemini", "Plan next week's newsletter", "marketing", ActivityItem.State.idle, 10800),
        ), defaultSource = "demo")
    }

    private val hexagon = RowIcon.svgURL(
        """<svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="32 32 192 192">""" +
            """<g fill="none" stroke="currentColor" stroke-width="16" stroke-linecap="round" stroke-linejoin="round"><path d="M128 48L200 88V168L128 208L56 168V88Z"/>""" +
            """<path d="M124 96a32 32 0 0 0 0 64"/><path d="M148 100V156M172 112V144"/></g></svg>""",
    )
}
