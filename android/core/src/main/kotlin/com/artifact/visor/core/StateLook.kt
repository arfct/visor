package com.artifact.visor.core

/**
 * How a state and reason are drawn (plan 2026-12-05-state-reasons, V3), as data, so the app maps
 * tones to colours and symbol names to images and the tables can be tested. Colour comes from the
 * state; the reason changes the symbol and, for `blocked` + `rate_limit`, the tone.
 */
data class StateLook(
    /** The LED's colour, when it has one. */
    val ledTone: Tone,
    val led: LED,
    /** The row's colour: its status lights when unlit, and its state symbol. */
    val rowTone: Tone,
    /** An SF Symbols name for the row, or none. The app maps it to its own icon set. */
    val symbol: String?,
) {
    /**
     * Where a tone sits in the Euclid palette (arfct/quantum): its hue, the step an LED lights at,
     * and the step it takes as a symbol or text on the dark panel.
     */
    data class Swatch(val hue: Euclid.Hue, val led: Int, val text: Int)

    /**
     * Chromatic LEDs light at their hue's natural step, where it has the most chroma; symbols at
     * the 400, as the catalogue draws a project's mark on dark. A dim tone is a darker step of its
     * hue, never the bright one made transparent.
     */
    enum class Tone {
        white, green, greenDim, orange, amber, red, blue, purple, secondary, tertiary;

        val rawValue: String get() = name

        val swatch: Swatch
            get() = when (this) {
                // Running's light: the palette's lightest neutral, bright white.
                white -> Swatch(Euclid.Hue.neutral, 50, 100)
                green -> Swatch(Euclid.Hue.green, natural(Euclid.Hue.green), 400)
                greenDim -> Swatch(Euclid.Hue.green, 700, 700)
                orange -> Swatch(Euclid.Hue.orange, natural(Euclid.Hue.orange), 400)
                amber -> Swatch(Euclid.Hue.amber, natural(Euclid.Hue.amber), 300)
                red -> Swatch(Euclid.Hue.red, natural(Euclid.Hue.red), 450)
                // Blue's natural step, the 750, is dark on black; it lights at the 600, red's row.
                blue -> Swatch(Euclid.Hue.blue, 600, 450)
                purple -> Swatch(Euclid.Hue.purple, natural(Euclid.Hue.purple), 400)
                secondary -> Swatch(Euclid.Hue.neutral, 550, 550)
                tertiary -> Swatch(Euclid.Hue.neutral, 750, 750)
            }

        /** The tone's LED colour. */
        val led: Euclid.P3 get() = swatch.let { Euclid.color(it.hue, it.led) }

        /** The tone as a symbol or text. */
        val text: Euclid.P3 get() = swatch.let { Euclid.color(it.hue, it.text) }

        private fun natural(hue: Euclid.Hue): Int = Euclid.natural.getValue(hue)

        companion object {
            val allCases: List<Tone> get() = entries
            fun fromRawValue(raw: String): Tone? = entries.firstOrNull { it.name == raw }
        }
    }

    sealed interface LED {
        /** No LED under the notch; the item is listed only. */
        data object none : LED

        /**
         * Active: beats hard ([LEDWave.working]). A flashing one beats twice as often and goes
         * nearly dark between beats ([LEDWave.attention]).
         */
        data class active(val flashing: Boolean) : LED

        /** Lit at [brightness] (0...1), with a shallow beat ([LEDWave.quiet]). */
        data class steady(val brightness: Double) : LED

        val isLit: Boolean get() = this != none

        /** The light's beat as [BoardSummary.beats] names it; null when unlit. */
        val name: String?
            get() = when (this) {
                none -> null
                is active -> if (flashing) "attention" else "working"
                is steady -> if (brightness < 1) "faint" else "quiet"
            }

        /** The brightest the light gets on its wave, 0 to 1. */
        val peak: Double
            get() = when (this) {
                none -> 0.0
                is active -> 1.0
                is steady -> brightness
            }

        companion object {
            /** The lit LED of that name; null for a name this version doesn't know. */
            operator fun invoke(name: String): LED? = when (name) {
                "attention" -> flashing
                "working" -> marquee
                "quiet" -> steady(1.0)
                "faint" -> steady(0.4)
                else -> null
            }
        }
    }

    private class Look(val led: LED, val ledTone: Tone, val row: Tone)

    companion object {

        /** Reasons that clear by themselves: `blocked` is drawn amber, not red, for these. */
        val selfClearing: Set<ActivityItem.Reason> = setOf(ActivityItem.Reason.rateLimit)

        /**
         * The light of something that wants the person: `needs_input` in amber, `blocked` in red,
         * and an unread item that is waiting or otherwise unlit in green.
         */
        val flashing: LED = LED.active(flashing = true)

        /** Work going on: the slower beat. */
        val marquee: LED = LED.active(flashing = false)

        /** The LED and row colour of each state (V3 table, first columns). */
        private fun byState(state: ActivityItem.State): Look = when (state) {
            // A to-do that can stay open for days: a shallow beat, so it marks the strip without
            // pulling the eye the way `needs_input` does.
            ActivityItem.State.userAction -> Look(LED.steady(1.0), Tone.purple, Tone.purple)
            ActivityItem.State.needsInput -> Look(flashing, Tone.amber, Tone.amber)
            ActivityItem.State.blocked -> Look(flashing, Tone.red, Tone.red)
            ActivityItem.State.running -> Look(marquee, Tone.white, Tone.green)
            ActivityItem.State.queued -> Look(LED.steady(0.4), Tone.green, Tone.greenDim)
            // Running's white, dim and with the shallow beat: open, with nothing under way.
            ActivityItem.State.waiting -> Look(LED.steady(0.4), Tone.white, Tone.secondary)
            ActivityItem.State.failed -> Look(LED.steady(1.0), Tone.red, Tone.red)
            ActivityItem.State.cancelled, ActivityItem.State.done, ActivityItem.State.idle ->
                Look(LED.none, Tone.tertiary, Tone.tertiary)
        }

        /** The row symbol of each state with no reason, or a reason not in [symbols]. */
        internal val defaultSymbol: Map<ActivityItem.State, String> = mapOf(
            ActivityItem.State.userAction to "flag",
            ActivityItem.State.needsInput to "ellipsis.bubble",
            ActivityItem.State.blocked to "exclamationmark.triangle",
            ActivityItem.State.queued to "clock",
            ActivityItem.State.failed to "xmark",
            ActivityItem.State.cancelled to "circle.slash",
            ActivityItem.State.done to "checkmark",
        )

        /** The row symbol for a reason with a state (V3 table, last column). */
        internal val symbols: Map<ActivityItem.State, Map<ActivityItem.Reason, String>> = mapOf(
            ActivityItem.State.needsInput to mapOf(
                ActivityItem.Reason.permission to "lock", ActivityItem.Reason.question to "questionmark",
                ActivityItem.Reason.plan to "checklist", ActivityItem.Reason.review to "eye", ActivityItem.Reason.auth to "key",
            ),
            ActivityItem.State.blocked to mapOf(
                ActivityItem.Reason.checks to "xmark.circle", ActivityItem.Reason.rateLimit to "hourglass",
                ActivityItem.Reason.quota to "hourglass", ActivityItem.Reason.auth to "key",
                ActivityItem.Reason.offline to "wifi.slash", ActivityItem.Reason.conflict to "arrow.triangle.merge",
                ActivityItem.Reason.stalled to "pause", ActivityItem.Reason.budget to "gauge.with.dots.needle.67percent",
            ),
            ActivityItem.State.running to mapOf(
                ActivityItem.Reason.background to "square.stack", ActivityItem.Reason.delegated to "arrow.triangle.branch",
                ActivityItem.Reason.starting to "circle.dotted",
            ),
            ActivityItem.State.queued to mapOf(ActivityItem.Reason.starting to "circle.dotted"),
            ActivityItem.State.waiting to mapOf(
                ActivityItem.Reason.interrupted to "stop", ActivityItem.Reason.review to "eye",
                ActivityItem.Reason.error to "exclamationmark.circle",
            ),
            ActivityItem.State.failed to mapOf(ActivityItem.Reason.timeout to "clock.badge.exclamationmark"),
            ActivityItem.State.done to mapOf(ActivityItem.Reason.skipped to "forward"),
            ActivityItem.State.idle to mapOf(
                ActivityItem.Reason.scheduled to "calendar", ActivityItem.Reason.paused to "pause",
                ActivityItem.Reason.external to "arrow.up.forward.square", ActivityItem.Reason.snoozed to "moon.zzz",
            ),
        )

        /** A short phrase for the row's second line when the item has no `ask` or `detail`. */
        val phrases: Map<ActivityItem.Reason, String> = mapOf(
            ActivityItem.Reason.permission to "Needs permission", ActivityItem.Reason.question to "Has a question",
            ActivityItem.Reason.plan to "Plan to approve", ActivityItem.Reason.review to "Ready for review",
            ActivityItem.Reason.auth to "Needs sign-in", ActivityItem.Reason.rateLimit to "Rate limited",
            ActivityItem.Reason.quota to "Out of quota", ActivityItem.Reason.checks to "Checks failed",
            ActivityItem.Reason.conflict to "Merge conflict", ActivityItem.Reason.stalled to "Stalled",
            ActivityItem.Reason.offline to "Offline", ActivityItem.Reason.error to "Error",
            ActivityItem.Reason.budget to "Over budget", ActivityItem.Reason.timeout to "Timed out",
            ActivityItem.Reason.refused to "Refused", ActivityItem.Reason.starting to "Waiting for a runner",
            ActivityItem.Reason.background to "Working in the background", ActivityItem.Reason.interrupted to "Interrupted",
            ActivityItem.Reason.scheduled to "Scheduled", ActivityItem.Reason.paused to "Paused",
            ActivityItem.Reason.user to "Cancelled", ActivityItem.Reason.superseded to "Superseded",
            ActivityItem.Reason.expired to "Expired", ActivityItem.Reason.skipped to "Skipped",
            ActivityItem.Reason.external to "Waiting elsewhere", ActivityItem.Reason.snoozed to "Snoozed",
            ActivityItem.Reason.delegated to "Delegated",
        )

        operator fun invoke(state: ActivityItem.State, reason: ActivityItem.Reason?): StateLook {
            val s = byState(state)
            val clears = state == ActivityItem.State.blocked && reason in selfClearing
            return StateLook(
                ledTone = if (clears) Tone.amber else s.ledTone,
                led = s.led,
                rowTone = if (clears) Tone.amber else s.row,
                symbol = reason?.let { symbols[state]?.get(it) } ?: defaultSymbol[state],
            )
        }

        /**
         * The look of an item: its state with its reason when that is known and valid (3.2). An
         * unread item (2.6) that is `waiting`, or whose state lights no LED, flashes green like
         * `needs_input`, so a finished turn nobody has read stands out under the notch; any other
         * lit state keeps its own colour.
         */
        operator fun invoke(item: ActivityItem): StateLook {
            val look = StateLook(item.state, item.knownReason)
            val flash = item.unread && (item.state == ActivityItem.State.waiting || !look.led.isLit)
            return if (flash) look.copy(led = flashing, ledTone = Tone.green) else look
        }

        /**
         * How dark a light is when off: its colour mixed this far toward black. Lights dim by
         * mixing toward black, not by turning transparent, so an off light is still its own colour.
         */
        const val offMix = 0.5

        /**
         * The factor a light's colour is multiplied by at [level] (0 off, 1 fully lit): 1 when lit,
         * `1 - offMix` when off, in a straight line between.
         */
        fun shade(level: Double): Double = 1 - offMix * (1 - maxOf(0.0, minOf(1.0, level)))

        /** The row's second line: `ask`, else `detail`, else the reason's phrase. */
        fun line(item: ActivityItem): String? = item.ask ?: item.detail ?: item.knownReason?.let { phrases[it] }

        private val ranked = listOf(
            ActivityItem.State.userAction, ActivityItem.State.needsInput, ActivityItem.State.blocked, ActivityItem.State.failed,
            ActivityItem.State.running, ActivityItem.State.queued, ActivityItem.State.waiting,
        )

        /** The order of lit items under the notch, most urgent first. */
        fun ledRank(s: ActivityItem.State): Int = ranked.indexOf(s).let { if (it < 0) 7 else it }
    }
}
