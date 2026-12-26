package com.artifact.visor.core

import java.io.File

/** The Swift suite's own fixtures, and the shared protocol ones in Tests/Fixtures/activity, read in place. */
object SharedFixture {
    private val own = File(checkNotNull(System.getProperty("visor.fixtures")) { "visor.fixtures is not set" })
    private val activity = own.resolve("../../Fixtures/activity")

    fun own(name: String): ByteArray = own.resolve(name).readBytes()
    fun data(name: String): ByteArray = activity.resolve(name).readBytes()
    fun json(name: String): JSONValue = parsed(data(name))
}

fun parsed(data: ByteArray): JSONValue = checkNotNull(JSONValue.parse(data)) { "not JSON" }

val JSONValue?.list: List<JSONValue> get() = (this as JSONValue.array).value
val JSONValue?.boolValue: Boolean? get() = (this as? JSONValue.bool)?.value

fun decode(s: String): List<ActivityItem> = VisorJSON.decodeItems(s.toByteArray())

/** Polls [until] for up to [seconds]; the caller asserts what it waited for. */
fun waitUntil(seconds: Double = 5.0, until: () -> Boolean): Boolean {
    val end = System.nanoTime() + (seconds * 1e9).toLong()
    while (System.nanoTime() < end) {
        if (until()) return true
        Thread.sleep(10)
    }
    return until()
}
