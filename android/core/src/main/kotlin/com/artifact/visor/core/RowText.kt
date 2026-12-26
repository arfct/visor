package com.artifact.visor.core

import java.time.Instant
import java.time.ZoneId
import java.time.chrono.IsoChronology
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeFormatterBuilder
import java.time.format.FormatStyle
import java.util.Locale

/**
 * The words of an item's row, so redaction and `resume_at` can be tested. The app adds the age to
 * the second line.
 */
data class RowText(
    val title: String,
    /**
     * The second line's parts, before the age: project, then ask, detail or the reason's phrase,
     * then "until 14:30" when the item resumes later.
     */
    val parts: List<String>,
    /** The tooltip's lines. */
    val tooltip: List<String>,
    /** A private item not yet revealed: its title, detail, summary and ask are hidden. */
    val redacted: Boolean,
) {
    /** A title's leading emoji and the title after it. */
    data class PrefixEmoji(val emoji: String, val rest: String)

    companion object {
        /** The title shown for a private item until it is revealed. */
        const val privateTitle = "Private session"

        /** Reasons whose row says when the item picks up again, from `resume_at`. */
        val resuming: Set<ActivityItem.Reason> = setOf(
            ActivityItem.Reason.scheduled, ActivityItem.Reason.snoozed, ActivityItem.Reason.paused,
            ActivityItem.Reason.rateLimit, ActivityItem.Reason.external,
        )

        /** The app an item's tool names, where rows tell two apps of one source apart. */
        val toolNames: Map<String, String> = mapOf("claude-code" to "Claude Code", "claude-desktop" to "Claude desktop")

        /**
         * The locale's date pattern for a skeleton (`jmm`, `EEEjmm` or `MMMdjmm`), which plain Java
         * has no equivalent for. An Android app should set this at launch to
         * `DateFormat.getBestDateTimePattern(locale, skeleton)`; the default approximates it.
         */
        @Volatile var bestPattern: (locale: Locale, skeleton: String) -> String = ::approximatePattern

        /**
         * A title's leading emoji and the title after it: "🚀 Ship 1.2" is ("🚀", "Ship 1.2"). The
         * emoji must be the first character and be followed by a space; a digit, `#` or `*` counts
         * only as a keycap ("1️⃣"). A row with no icon of its own draws the emoji as its icon.
         */
        fun prefixEmoji(title: String): PrefixEmoji? {
            if (title.isEmpty()) return null
            val first = prefixGraphemes(title.take(64), 1)
            if (!isEmoji(first)) return null
            val after = title.substring(first.length)
            if (after.isEmpty() || !isWhitespaceOrNewline(after[0])) return null
            val rest = after.trimStart(::isWhitespaceOrNewline)
            return if (rest.isEmpty()) null else PrefixEmoji(first, rest)
        }

        internal fun isEmoji(c: String): Boolean {
            if (c.isEmpty()) return false
            val head = c.codePointAt(0)
            if (EmojiData.isEmojiPresentation(head)) return true
            // Text-default emoji (☀, ❤) are emoji with the variation selector; keycaps carry U+20E3.
            return EmojiData.isEmoji(head) && ('\uFE0F' in c || '\u20E3' in c)
        }

        /**
         * The row's lead: the app ("Claude desktop") and, for an item from another machine, which
         * one ("on Magritte"). GitHub items belong to no machine and get no machine label.
         */
        fun lead(item: ActivityItem, elsewhere: String?): String? {
            val app = item.tool?.let { toolNames[it] }
            val machine = if (item.source == "github") null else elsewhere?.let { "on $it" }
            return listOfNotNull(app, machine).joinToString(" ").ifEmpty { null }
        }

        /** [elsewhere] is the name of the machine the item comes from, when that isn't this device. */
        operator fun invoke(
            item: ActivityItem,
            revealed: Boolean = false,
            elsewhere: String? = null,
            now: Instant = currentDate(),
            locale: Locale = Locale.getDefault(),
            timeZone: ZoneId = ZoneId.systemDefault(),
        ): RowText {
            val redacted = item.isPrivate && !revealed
            val lead = lead(item, elsewhere)
            val words =
                if (redacted) item.knownReason?.let { StateLook.phrases[it] } ?: item.state.rawValue
                else StateLook.line(item) ?: item.state.rawValue
            return RowText(
                title = if (redacted) privateTitle else item.title,
                parts = listOfNotNull(lead, item.project, words, until(item, now, locale, timeZone)),
                tooltip = if (redacted) listOf(privateTitle, "Click to show") else listOfNotNull(item.title, lead, item.detail, item.url),
                redacted = redacted,
            )
        }

        /**
         * "until 14:30" (or "until Tue 14:30" on another day) for an item with a resuming reason
         * and a `resume_at` still ahead.
         */
        fun until(
            item: ActivityItem,
            now: Instant,
            locale: Locale = Locale.getDefault(),
            timeZone: ZoneId = ZoneId.systemDefault(),
        ): String? {
            val t = item.resumeAt ?: return null
            if (item.knownReason !in resuming || t <= now) return null
            val at = t.atZone(timeZone)
            val skeleton = when {
                at.toLocalDate() == now.atZone(timeZone).toLocalDate() -> "jmm"
                t.timeIntervalSince(now) < 6 * 86400 -> "EEEjmm"
                else -> "MMMdjmm"
            }
            return "until " + DateTimeFormatter.ofPattern(bestPattern(locale, skeleton), locale).format(at)
        }

        private fun approximatePattern(locale: Locale, skeleton: String): String {
            fun pattern(date: FormatStyle?, time: FormatStyle?) =
                DateTimeFormatterBuilder.getLocalizedDateTimePattern(date, time, IsoChronology.INSTANCE, locale)
            val time = pattern(null, FormatStyle.SHORT)
            val date = pattern(FormatStyle.SHORT, null)
            return when (skeleton) {
                "jmm" -> time
                "EEEjmm" -> "EEE $time"
                else -> (if (date.indexOf('M') < date.indexOf('d')) "MMM d" else "d MMM") + ", $time"
            }
        }
    }
}
