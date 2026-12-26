package com.artifact.visor.core

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Test
import com.artifact.visor.core.StateLook.LED

/** The Swift SidePulseTests that are about [LEDWave]; the USB light itself is the Mac's alone. */
class LEDWaveTests {
    private fun times(by: Double) = generateSequence(0) { it + 1 }.map { it * by }.takeWhile { it < LEDWave.period }

    @Test fun testAttentionBeatsTwiceAsOftenAsTheRest() {
        fun flares(led: LED): List<Int> {
            val v = (0 until 200).map { LEDWave.level(led, slot = 0.0, t = it / 100.0) }
            return (0 until 200).filter { v[it] > 0.99 * led.peak && v[it] > v[(it + 199) % 200] && v[it] >= v[(it + 1) % 200] }
        }
        assertEquals(listOf(11, 111), flares(StateLook.flashing))
        assertEquals(listOf(28), flares(StateLook.marquee))
        assertEquals(listOf(18), flares(LED.steady(1.0)))
        assertEquals(listOf(18), flares(LED.steady(0.4)))
    }

    @Test fun testABeatDropsFlaresAndSettles() {
        for (b in listOf(LEDWave.attention, LEDWave.working, LEDWave.quiet)) {
            assertEquals(b.low, b.level(0.0), 1e-9)
            assertEquals(b.high, b.level(b.rise), 1e-9)
            // The working beat is dropping toward its echo by then.
            if (b.echo == 0.0) assertEquals(b.rest + (b.high - b.rest) / Math.E, b.level(b.rise + b.settle), 0.02)
            assertEquals(b.low, b.level(b.every - 1e-6), 1e-4, "no step where it loops")
            assertEquals(b.level(0.3), b.level(0.3 - LEDWave.period), 1e-9)
        }
    }

    @Test fun testWorkingBeatsAgainHalfwayAThirdAsStrong() {
        val b = LEDWave.working
        val half = b.every / 2
        assertEquals((b.low - b.rest) / 3, b.level(half) - b.rest, 1e-9)
        assertEquals(b.level(half), b.level(half - 1e-6), 1e-4, "no step into the second beat")
        assertEquals((b.high - b.rest) / 3, b.level(half + b.rise) - b.rest, 1e-9)
        assertEquals((b.high - b.low) / 3, b.level(half + b.rise) - b.level(half), 1e-9)
    }

    @Test fun testLessMotionKeepsThePeakAndShrinksTheDips() {
        for (led in listOf(StateLook.flashing, StateLook.marquee, LED.steady(1.0), LED.steady(0.4))) {
            for (t in times(by = 0.01)) {
                val full = LEDWave.level(led, slot = 2.0, t = t)
                assertEquals((led.peak - full) / 3, led.peak - LEDWave.level(led, slot = 2.0, t = t, motion = LEDWave.Motion.subtle), 1e-9)
                assertEquals(led.peak, LEDWave.level(led, slot = 2.0, t = t, motion = LEDWave.Motion.still))
            }
        }
    }

    @Test fun testAverageIsTheFullBeatsMeanLevel() {
        assertEquals(0.53, LEDWave.average(StateLook.flashing), 0.005)
        assertEquals(0.566, LEDWave.average(StateLook.marquee), 0.005)
        assertEquals(0.846, LEDWave.average(LED.steady(1.0)), 0.005)
        assertEquals(0.4 * 0.846, LEDWave.average(LED.steady(0.4)), 0.005)
        assertEquals(0.0, LEDWave.average(LED.none))
    }

    @Test fun testTheBeatTravelsRight() {
        for (led in listOf(StateLook.flashing, StateLook.marquee, LED.steady(1.0))) {
            for (t in times(by = 0.13)) {
                assertEquals(LEDWave.level(led, slot = 4.0, t = t), LEDWave.level(led, slot = 5.0, t = t + LEDWave.step), 1e-9)
            }
        }
    }
}
