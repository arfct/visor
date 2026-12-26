package com.artifact.visor.core

import java.math.BigDecimal
import java.math.RoundingMode
import java.text.BreakIterator
import java.time.Duration
import java.time.Instant
import java.time.temporal.ChronoUnit

// What the Swift sources get from Foundation. Dates are `Instant`; intervals are seconds as Double.

/** Now, to the microsecond: what an epoch-seconds double can carry there and back unchanged. */
fun currentDate(): Instant = Instant.now().truncatedTo(ChronoUnit.MICROS)

/** The instant [seconds] after 1970, held inside what `Instant` can represent. */
fun instantOf(seconds: Double): Instant {
    if (seconds.isNaN()) return Instant.EPOCH
    if (seconds >= Instant.MAX.epochSecond.toDouble()) return Instant.MAX
    if (seconds <= Instant.MIN.epochSecond.toDouble()) return Instant.MIN
    // Through the shortest decimal form, so 1796488413.28 is .28 exactly and not .2799999714.
    val d = BigDecimal(seconds.toString())
    val whole = d.setScale(0, RoundingMode.FLOOR)
    val nanos = d.subtract(whole).movePointRight(9).setScale(0, RoundingMode.DOWN).toLong()
    return Instant.ofEpochSecond(whole.toLong(), nanos)
}

val Instant.timeIntervalSince1970: Double
    get() = BigDecimal.valueOf(epochSecond).add(BigDecimal.valueOf(nano.toLong(), 9)).toDouble()

/** Seconds from [other] to this. */
fun Instant.timeIntervalSince(other: Instant): Double {
    val d = Duration.between(other, this)
    return d.seconds + d.nano / 1e9
}

fun Instant.addingTimeInterval(seconds: Double): Instant {
    val limit = Instant.MAX.epochSecond.toDouble()
    if (epochSecond + seconds >= limit) return Instant.MAX
    if (epochSecond + seconds <= -limit) return Instant.MIN
    val whole = Math.floor(seconds)
    return plusSeconds(whole.toLong()).plusNanos(Math.round((seconds - whole) * 1e9))
}

/** The user-perceived characters of a string, which is what Swift's `Character` counts. */
internal fun graphemes(s: String): List<String> {
    val it = BreakIterator.getCharacterInstance()
    it.setText(s)
    val out = ArrayList<String>()
    var start = it.first()
    var end = it.next()
    while (end != BreakIterator.DONE) {
        out.add(s.substring(start, end))
        start = end
        end = it.next()
    }
    return out
}

/** The first [n] user-perceived characters. */
internal fun prefixGraphemes(s: String, n: Int): String {
    if (s.length <= n) return s
    val it = BreakIterator.getCharacterInstance()
    it.setText(s)
    val end = it.next(n)
    return if (end == BreakIterator.DONE) s else s.substring(0, end)
}

internal fun isWhitespace(c: Char): Boolean = c == '\t' || Character.getType(c) == Character.SPACE_SEPARATOR.toInt()
internal fun isWhitespaceOrNewline(c: Char): Boolean = isWhitespace(c) || c in '\n'..'\r' || c == '\u0085' || c == '\u2028' || c == '\u2029'

/** `trimmingCharacters(in: .whitespaces)`. */
internal fun String.trimWhitespaces(): String = trim(::isWhitespace)

/** `trimmingCharacters(in: .whitespacesAndNewlines)`. */
internal fun String.trimWhitespacesAndNewlines(): String = trim(::isWhitespaceOrNewline)
