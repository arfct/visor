package com.artifact.visor.core

import kotlin.math.exp
import kotlin.math.floor

/**
 * The motion every lit LED runs, on one clock, so every light that reads it stays in step however
 * and whenever it arrived.
 *
 * It is a heartbeat. A light rests at one level, drops just before the beat, flares, and settles
 * back to rest, and the beat travels left to right along the strip, [step] seconds an LED spacing.
 * Every light takes the beat that starts each [period]; one that wants the person takes another
 * halfway between, and work going on takes a faint one there. [Motion] scales it all.
 */
object LEDWave {
    /**
     * How much of the beat the lights show. The brightest level stays where it is, and the dips
     * below it shrink, so less motion is brighter, never dimmer.
     */
    enum class Motion {
        full, subtle, still;

        val rawValue: String get() = name

        /** The part of each dip below the brightest level that is left. */
        val depth: Double
            get() = when (this) {
                full -> 1.0
                subtle -> 1.0 / 3
                still -> 0.0
            }

        companion object {
            val allCases: List<Motion> get() = entries
            fun fromRawValue(raw: String): Motion? = entries.firstOrNull { it.name == raw }
        }
    }

    /** One kind of light's beat. Levels are relative to fully lit; times are in seconds. */
    data class Beat(
        /** The time from one beat to the next. */
        val every: Double,
        /** The level the light settles toward between beats. */
        val rest: Double,
        /** How long the drop before a beat takes, and the level it reaches. */
        val drop: Double,
        val low: Double,
        /** How long the flare takes, and the level it reaches. */
        val rise: Double,
        val high: Double,
        /** After the flare, the light closes on [rest] by a factor of e every [settle] seconds. */
        val settle: Double,
        /**
         * The strength of a second beat halfway through [every], against the first: its drop and
         * its flare reach this much of the way from [rest]. 0 for none.
         */
        val echo: Double = 0.0,
    ) {
        /** The level [t] seconds after a beat starts. It repeats every [every] seconds, with no step where it loops. */
        fun level(t: Double): Double {
            var x = t - floor(t / every) * every
            // The strength of the beat under way and of the one it drops into, and the time
            // between them.
            var now = 1.0
            var next = 1.0
            var gap = every
            if (echo > 0) {
                gap = every / 2
                if (x < gap) {
                    next = echo
                } else {
                    now = echo
                    x -= gap
                }
            }
            fun reach(level: Double, strength: Double) = rest + (level - rest) * strength
            if (x < rise) {
                val u = x / rise
                return reach(low, now) + (reach(high, now) - reach(low, now)) * u * (2 - u)
            }
            val v = reach(high, now) + (rest - reach(high, now)) * (1 - exp(-(x - rise) / settle))
            // A fainter beat's drop is shorter by as much.
            val fall = minOf(drop * next, gap - rise)
            val u = (x - (gap - fall)) / fall
            return if (u <= 0) v else v + (reach(low, next) - v) * u * u * (3 - 2 * u)
        }
    }

    /** The clock's period: every motion repeats within it, so one period of keyframes loops. */
    const val period: Double = 2.0

    /** How much later a beat reaches each LED spacing to the right. */
    const val step: Double = 0.05

    /** Something that wants the person: it beats twice a period and goes nearly dark between. */
    val attention = Beat(every = period / 2, rest = 0.0, drop = 0.25, low = 0.15, rise = 0.11, high = 1.0, settle = 0.6)

    /**
     * Work going on: a long dim, then a flare, once a period, and a third of that beat halfway
     * between, so a little motion always passes through.
     */
    val working = Beat(every = period, rest = 0.6, drop = 1.0, low = 0.1, rise = 0.28, high = 1.0, settle = 0.22, echo = 1.0 / 3)

    /** Everything else lit: a shallow beat once a period. */
    val quiet = Beat(every = period, rest = 0.8, drop = 0.45, low = 0.65, rise = 0.18, high = 1.0, settle = 0.6)

    /** The beat [led] runs, or null for one that isn't lit. */
    internal fun beat(led: StateLook.LED): Beat? = when (led) {
        is StateLook.LED.active -> if (led.flashing) attention else working
        is StateLook.LED.steady -> quiet
        StateLook.LED.none -> null
    }

    /**
     * The average of [led]'s level over a period of the full beat. With no motion, the light it
     * casts holds here while the LED itself stays at its peak: held at the peak, the cast light
     * washes out toward white and no longer shows the LED's color.
     */
    fun average(led: StateLook.LED): Double {
        val n = 200
        return (0 until n).sumOf { level(led, slot = 0.0, t = period * it / n) } / n
    }

    /**
     * An LED's brightness, relative to fully lit, [t] seconds into the shared clock, [slot] LED
     * spacings right of the strip's center. [motion] shrinks its dips below the light's peak.
     */
    fun level(led: StateLook.LED, slot: Double, t: Double, motion: Motion = Motion.full): Double {
        val beat = beat(led) ?: return 0.0
        return led.peak * (1 - motion.depth * (1 - beat.level(t - slot * step)))
    }
}
