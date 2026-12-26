package com.artifact.visor.core

import java.time.Instant

/**
 * The whole board in a few words and lights: what the phone's Live Activity and widget show
 * (docs/plans/2026-12-25-ios-app.md). Its JSON is the Live Activity's content state, which the
 * relay's push sender writes too (arfct/multiplexer, `mux/push.py`): change one, change both.
 */
data class BoardSummary(
    /** `running` and `queued` items. */
    val working: Int = 0,
    /** `user_action`, `needs_input`, `blocked` and `failed` items. */
    val needs: Int = 0,
    /** The tones of the lit items, most urgent first, at most [maxLights]. */
    val lights: List<String> = emptyList(),
    /**
     * How each of [lights] beats (`StateLook.LED.name`), in the same order: a blocked item and a
     * failed one are both red, but only the first flashes. Null from a sender that leaves it out.
     */
    val beats: List<String>? = null,
    /**
     * The most urgent lit item: its title, second line, row tone, symbol, and when it entered its
     * state, in epoch seconds. All null when nothing is lit.
     */
    val title: String? = null,
    val line: String? = null,
    val tone: String? = null,
    val symbol: String? = null,
    val since: Double? = null,
) {
    /** A light's tone and beat. */
    data class Light(val tone: StateLook.Tone, val led: StateLook.LED)

    /** Whether there is anything for a Live Activity to show. */
    val isQuiet: Boolean get() = working == 0 && needs == 0

    /** "2 need you", "3 working", or "All quiet". */
    val headline: String
        get() = when {
            needs == 1 -> "1 needs you"
            needs > 0 -> "$needs need you"
            working > 0 -> "$working working"
            else -> "All quiet"
        }

    val lightTones: List<StateLook.Tone> get() = lights.map { StateLook.Tone.fromRawValue(it) ?: StateLook.Tone.secondary }

    /** Each light's tone and beat. Without [beats], running's white works and the rest hold a shallow beat. */
    val leds: List<Light>
        get() = lightTones.mapIndexed { n, tone ->
            val named = beats?.getOrNull(n)?.let { StateLook.LED(it) }
            Light(tone, named ?: if (tone == StateLook.Tone.white) StateLook.marquee else StateLook.LED.steady(1.0))
        }

    val rowTone: StateLook.Tone get() = tone?.let(StateLook.Tone::fromRawValue) ?: StateLook.Tone.secondary

    /** The content state's JSON. Null fields are left out. */
    fun toJSON(): JSONValue.object_ = JSONValue.object_(buildMap {
        fun strings(l: List<String>) = JSONValue.array(l.map(JSONValue::string))
        put("working", JSONValue.number(working.toDouble()))
        put("needs", JSONValue.number(needs.toDouble()))
        put("lights", strings(lights))
        beats?.let { put("beats", strings(it)) }
        title?.let { put("title", JSONValue.string(it)) }
        line?.let { put("line", JSONValue.string(it)) }
        tone?.let { put("tone", JSONValue.string(it)) }
        symbol?.let { put("symbol", JSONValue.string(it)) }
        since?.let { put("since", JSONValue.number(it)) }
    })

    companion object {
        const val maxLights = 12
        const val maxText = 120

        val needing: Set<ActivityItem.State> =
            setOf(ActivityItem.State.userAction, ActivityItem.State.needsInput, ActivityItem.State.blocked, ActivityItem.State.failed)
        val workingStates: Set<ActivityItem.State> = setOf(ActivityItem.State.running, ActivityItem.State.queued)

        /** [items] in the store's order, already filtered. A private item's words are hidden (2.7). */
        operator fun invoke(items: List<ActivityItem>): BoardSummary {
            val lit = urgent(items.filter { StateLook(it).led.isLit })
            val shown = lit.take(maxLights).map { StateLook(it) }
            val counts = BoardSummary(
                working = items.count { it.state in workingStates },
                needs = items.count { it.state in needing },
                lights = shown.map { it.ledTone.rawValue },
                beats = shown.mapNotNull { it.led.name },
            )
            val lead = lit.firstOrNull() ?: return counts
            val look = StateLook(lead)
            return counts.copy(
                title = ActivityItem.clip(if (lead.isPrivate) RowText.privateTitle else lead.title, maxText),
                line = line(lead)?.let { ActivityItem.clip(it, maxText) },
                tone = look.rowTone.rawValue,
                symbol = look.symbol,
                since = lead.stateSince?.timeIntervalSince1970,
            )
        }

        /**
         * [items] by [StateLook.ledRank], then the newest state first. Not `updatedAt`, which moves
         * with every tool call and would keep changing the lead. The relay orders them the same way.
         */
        fun urgent(items: List<ActivityItem>): List<ActivityItem> = items.sortedWith(
            compareBy<ActivityItem> { StateLook.ledRank(it.state) }
                .thenByDescending { it.stateSince ?: Instant.MIN }
                .thenBy { it.key },
        )

        /** An item's second line outside the app: only the reason or state of a private one. */
        fun line(item: ActivityItem): String? =
            if (!item.isPrivate) StateLook.line(item)
            else item.knownReason?.let { StateLook.phrases[it] } ?: item.state.rawValue.replace("_", " ")

        /** Reads a content state; null when a field is missing or has the wrong type. */
        fun fromJSON(v: JSONValue): BoardSummary? {
            val o = (v as? JSONValue.object_)?.value ?: return null
            var ok = true
            fun <T> read(key: String, required: Boolean = false, f: (JSONValue) -> T?): T? {
                val field = o[key]?.takeIf { it != JSONValue.null_ }
                val out = field?.let(f)
                if (out == null && (field != null || required)) ok = false
                return out
            }
            fun int(key: String) = read(key, required = true) { n ->
                n.numberValue?.takeIf { it == Math.rint(it) && Math.abs(it) <= Int.MAX_VALUE }?.toInt()
            }
            fun strings(key: String, required: Boolean = false) = read(key, required) { a ->
                (a as? JSONValue.array)?.value?.map { it.stringValue }?.takeIf { null !in it }?.filterNotNull()
            }
            fun string(key: String) = read(key) { it.stringValue }
            val out = BoardSummary(
                int("working") ?: 0, int("needs") ?: 0, strings("lights", required = true) ?: emptyList(), strings("beats"),
                string("title"), string("line"), string("tone"), string("symbol"), read("since") { it.numberValue },
            )
            return if (ok) out else null
        }
    }
}
