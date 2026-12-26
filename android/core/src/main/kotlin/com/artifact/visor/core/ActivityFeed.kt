package com.artifact.visor.core

import java.time.Instant
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * Serves what this device observes itself as an activity server (protocol section 5): descriptor,
 * snapshot with ETag, and an SSE stream with resume.
 *
 * The feed compares each new state with the last one and turns the difference into `upsert`,
 * `remove` and `directory` events, at most four times a second. Visor is not a relay: items it
 * reads from other servers are not served again.
 *
 * Thread-safe. A [Subscriber]'s functions are called one at a time, on any thread.
 */
class ActivityFeed(private val store: ActivityStore) : AutoCloseable {
    class Subscriber(
        /** Writes bytes to the connection; false when it has gone. */
        val write: (ByteArray) -> Boolean,
        val close: () -> Unit,
        val scope: String,
        /** Extended states the client named in `states=` (3.4); others go out as their fallback. */
        val accepted: Set<ActivityItem.State> = emptySet(),
    )

    private class Event(val seq: Int, val at: Instant, val name: String, val data: ByteArray)

    @Volatile var heartbeat: Double = 15.0
    @Volatile var maxStreams = 32
    @Volatile var capabilities = listOf("snapshot", "events", "directory", "push", "hooks")
    @Volatile var originName: String? = null
    @Volatile var software = "visor"
    @Volatile var auth = "none"

    private val lock = ReentrantLock()
    private val start = Instant.now().epochSecond
    private var seq = 0
    private val ring = ArrayDeque<Event>()
    private var lastItems: Map<String, ActivityItem> = emptyMap()
    private var lastDirectory = ActivityDirectory()
    private var lastSources: List<JSONValue> = emptyList()
    private val subscribers = LinkedHashMap<UUID, Subscriber>()
    private val lastWrite = HashMap<UUID, Instant>()
    private var pending = false
    private var lastRefresh = Instant.EPOCH
    private var timer: ScheduledExecutorService? = null
    private var observer: UUID? = null

    init {
        diff() // the starting state is the snapshot, not a burst of upserts
        lastSources = sourceList()
    }

    fun startWatching() {
        lock.withLock {
            if (timer != null) return
            val t = Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "visor.feed").apply { isDaemon = true } }
            timer = t
            // A change may still arrive while close() shuts the timer down; there is nothing to do then.
            observer = store.observe(on = { r -> runCatching { t.execute(r) } }) { schedule(t) }
            t.scheduleWithFixedDelay(::tick, 1, 1, TimeUnit.SECONDS)
        }
    }

    /** Stops watching the store: what Swift does when the feed is released. */
    override fun close() {
        lock.withLock {
            observer?.let(store::removeObserver)
            timer?.shutdownNow()
            observer = null
            timer = null
        }
    }

    val cursor: String get() = lock.withLock { cursorString(seq) }
    val streamCount: Int get() = lock.withLock { subscribers.size }

    private fun cursorString(n: Int) = "$start-$n"

    // Documents

    private fun origin() = JSONValue.object_(buildMap {
        put("id", JSONValue.string(store.origin))
        originName?.let { put("name", JSONValue.string(it)) }
    })

    fun descriptor(): JSONValue.object_ = JSONValue.object_(mapOf(
        "protocol" to JSONValue.string("activity"),
        "versions" to JSONValue.array(listOf(JSONValue.number(1.0))),
        "origin" to origin(),
        "software" to JSONValue.string(software),
        "capabilities" to JSONValue.array(capabilities.map(JSONValue::string)),
        "auth" to JSONValue.string(auth),
        "heartbeat" to JSONValue.number(heartbeat),
        "states" to JSONValue.array(extendedStates.map { JSONValue.string(it.rawValue) }),
        "limits" to JSONValue.object_(mapOf("max_streams" to JSONValue.number(maxStreams.toDouble()))),
    ))

    class Snapshot(val body: ByteArray, val etag: String)

    /**
     * The snapshot as JSON, and its ETag, for a client that accepts [accepting] beyond the base
     * states.
     */
    fun snapshot(scope: String = "all", accepting: Set<ActivityItem.State> = emptySet()): Snapshot = lock.withLock {
        flush()
        Snapshot(snapshotData(accepting), "\"${cursorString(seq)}${etagTag(accepting)}\"")
    }

    private fun snapshotData(accepting: Set<ActivityItem.State>): ByteArray = JSONValue.object_(mapOf(
        "protocol" to JSONValue.string("activity"),
        "version" to JSONValue.number(1.0),
        "origin" to origin(),
        "taken_at" to JSONValue.number(currentDate().timeIntervalSince1970),
        "cursor" to JSONValue.string(cursorString(seq)),
        "origins" to JSONValue.array(listOf(originStatus())),
        "items" to JSONValue.array(lastItems.values.sortedBy { it.key }.map { it.toJSON(accepting = accepting) }),
        "directory" to lastDirectory.toJSON(),
    )).encoded()

    /** This origin's entry in `origins`: ok, no relays, and the health of each source it serves. */
    private fun originStatus(): JSONValue = JSONValue.object_(origin().value + mapOf(
        "ok" to JSONValue.bool(true),
        "via" to JSONValue.array(emptyList()),
        "sources" to JSONValue.array(sourceList()),
    ))

    private fun sourceList(): List<JSONValue> =
        store.allStatuses.filter { it.kind != "activity" && it.kind != "poll" }.map { s ->
            JSONValue.object_(buildMap {
                put("id", JSONValue.string(s.id))
                put("ok", JSONValue.bool(s.health == SourceStatus.Health.ok || s.health == SourceStatus.Health.unknown))
                if (s.message != null && s.health != SourceStatus.Health.ok) put("error", JSONValue.string(PaseoWire.redact(s.message)))
            })
        }

    // Changes

    private fun schedule(t: ScheduledExecutorService) {
        lock.withLock {
            if (pending) return
            pending = true
            val wait = (0.25 - Instant.now().timeIntervalSince(lastRefresh)).coerceIn(0.0, 0.25)
            t.schedule({
                lock.withLock {
                    pending = false
                    lastRefresh = Instant.now()
                    flush().forEach(::broadcast)
                }
            }, (wait * 1000).toLong(), TimeUnit.MILLISECONDS)
        }
    }

    /** Diffs now (under the lock) and records the events. Returns them. */
    private fun flush(): List<Event> {
        val (upserts, removes, dir) = diff()
        val sources = sourceList()
        val sourcesChanged = sources != lastSources
        lastSources = sources
        val out = ArrayList<Event>()
        fun add(name: String, obj: JSONValue) {
            seq += 1
            out.add(Event(seq, Instant.now(), name, obj.encoded()))
        }
        fun items(l: List<JSONValue>) = JSONValue.object_(mapOf("items" to JSONValue.array(l)))
        if (dir != null) add("directory", dir)
        for (chunk in upserts.chunked(200)) add("upsert", items(chunk.map { it.toJSON() }))
        if (removes.isNotEmpty()) {
            add("remove", items(removes.map {
                JSONValue.object_(mapOf(
                    "origin" to JSONValue.string(it.origin), "source" to JSONValue.string(it.source), "id" to JSONValue.string(it.id),
                ))
            }))
        }
        // A source's health changed: the origin's entry again, so streams and the snapshot's ETag
        // move with it.
        if (sourcesChanged) add("status", JSONValue.object_(mapOf("origins" to JSONValue.array(listOf(originStatus())))))
        ring.addAll(out)
        trimRing()
        return out
    }

    /** At least 1,000 events or 5 minutes, whichever is less to hold (5.5). */
    private fun trimRing() {
        val cutoff = Instant.now().minusSeconds(300)
        while (ring.isNotEmpty() && (ring.first().at < cutoff || ring.size > 1000)) ring.removeFirst()
    }

    private data class Diff(val upserts: List<ActivityItem>, val removes: List<ActivityItem>, val directory: JSONValue?)

    private fun diff(): Diff {
        val items = store.visible(paths = setOf(ActivityStore.localPath))
        val old = lastItems
        val now = items.associateBy { it.key }
        lastItems = now
        val dir = store.localDirectory()
        var patch: JSONValue? = null
        if (dir != lastDirectory) {
            fun <T> changes(new: Map<String, T>, old: Map<String, T>, json: (T) -> JSONValue): JSONValue = JSONValue.object_(
                new.filter { old[it.key] != it.value }.mapValues { json(it.value) } +
                    (old.keys - new.keys).associateWith { JSONValue.null_ },
            )
            patch = JSONValue.object_(mapOf(
                "projects" to changes(dir.projects, lastDirectory.projects) { it.toJSON() },
                "people" to changes(dir.people, lastDirectory.people) { it.toJSON() },
            ))
            lastDirectory = dir
        }
        return Diff(items.filter { old[it.key] != it }, old.values.filter { it.key !in now }, patch)
    }

    // Streams

    /** Adds a stream. Returns null when there are already [maxStreams] (the caller answers 503). */
    fun subscribe(lastEventID: String?, sub: Subscriber): UUID? = lock.withLock {
        if (subscribers.size >= maxStreams) return null
        flush().forEach(::broadcast)
        val from = resumePoint(lastEventID)
        val hello = JSONValue.object_(mapOf(
            "version" to JSONValue.number(1.0),
            "origin" to JSONValue.object_(mapOf("id" to JSONValue.string(store.origin))),
            "heartbeat" to JSONValue.number(heartbeat),
            "resumed" to JSONValue.bool(from != null),
        ))
        var out = frame("hello", hello.encoded())
        if (from != null) {
            for (e in ring) if (e.seq > from) out += frame(e.name, downgrade(e.name, e.data, sub.accepted), cursorString(e.seq))
        } else {
            out += frame("snapshot", snapshotData(sub.accepted), cursorString(seq))
        }
        if (!sub.write(out)) return null
        val id = UUID.randomUUID()
        subscribers[id] = sub
        lastWrite[id] = Instant.now()
        id
    }

    fun unsubscribe(id: UUID) = lock.withLock { drop(id) }

    private fun drop(id: UUID) {
        subscribers.remove(id)
        lastWrite.remove(id)
    }

    /** The sequence number to resume after, when the cursor is ours and still held. */
    private fun resumePoint(cursor: String?): Int? {
        if (cursor == null || cursor.substringBeforeLast("-", "") != "$start") return null
        val n = cursor.substringAfterLast("-").toIntOrNull() ?: return null
        if (n > seq) return null
        if (n == seq) return n
        val oldest = ring.firstOrNull()?.seq ?: return null
        return if (n >= oldest - 1) n else null
    }

    private fun broadcast(e: Event) =
        send(subscribers.keys.toList()) { frame(e.name, downgrade(e.name, e.data, it.accepted), cursorString(e.seq)) }

    /** [to] is a copy, since a subscriber may unsubscribe from inside its own write. */
    private fun send(to: List<UUID>, bytes: (Subscriber) -> ByteArray) {
        for (id in to) {
            val sub = subscribers[id] ?: continue
            if (sub.write(bytes(sub))) lastWrite[id] = Instant.now() else drop(id)
        }
    }

    private fun tick() = lock.withLock {
        trimRing()
        val now = currentDate()
        val ping = frame("ping", JSONValue.object_(mapOf("at" to JSONValue.number(now.timeIntervalSince1970))).encoded())
        send(subscribers.keys.filter { now.timeIntervalSince(lastWrite[it] ?: Instant.EPOCH) >= heartbeat }) { ping }
    }

    /** Sends `bye` to every stream and closes them. */
    fun closeAll(reason: String = "stopping", retry: Double = 2.0) = lock.withLock {
        val bye = frame("bye", JSONValue.object_(mapOf("reason" to JSONValue.string(reason), "retry" to JSONValue.number(retry))).encoded())
        for (sub in subscribers.values.toList()) {
            sub.write(bye)
            sub.close()
        }
        subscribers.clear()
        lastWrite.clear()
    }

    companion object {
        /** The extended states this server sends to clients that ask (3.4). */
        val extendedStates: List<ActivityItem.State> =
            listOf(ActivityItem.State.queued, ActivityItem.State.cancelled, ActivityItem.State.userAction)

        /** The extended states a `states=` query value names. Unknown and base names are ignored. */
        fun acceptedStates(query: String?): Set<ActivityItem.State> = (query ?: "").split(",")
            .mapNotNull { ActivityItem.State.fromRawValue(it.trimWhitespaces().lowercase()) }
            .filterTo(LinkedHashSet()) { it in ActivityItem.State.fallback }

        /** Distinguishes the ETag of each rendering of the same cursor. */
        internal fun etagTag(accepting: Set<ActivityItem.State>): String {
            val names = extendedStates.filter { it in accepting }.map { it.rawValue }
            return if (names.size == extendedStates.size) "" else "." + names.ifEmpty { listOf("base") }.joinToString(".")
        }

        /**
         * An event's data as written for a client that accepts [accepting]: the states of its
         * items replaced by their fallbacks (3.4). Events are recorded with true states.
         */
        internal fun downgrade(name: String, data: ByteArray, accepting: Set<ActivityItem.State>): ByteArray {
            if ((name != "upsert" && name != "snapshot") || accepting.containsAll(extendedStates)) return data
            val obj = JSONValue.parse(data) as? JSONValue.object_ ?: return data
            val items = (obj["items"] as? JSONValue.array)?.value ?: return data
            var changed = false
            val out = items.map { i ->
                if (i !is JSONValue.object_) return data
                val s = i["state"]?.stringValue?.let(ActivityItem.State::fromRawValue)
                val d = s?.downgraded(accepting)
                if (d == null || d == s) return@map i
                changed = true
                JSONValue.object_(i.value + ("state" to JSONValue.string(d.rawValue)))
            }
            return if (changed) JSONValue.object_(obj.value + ("items" to JSONValue.array(out))).encoded(escapeSlashes = false) else data
        }

        internal fun frame(name: String, data: ByteArray, id: String? = null): ByteArray =
            ((if (id != null) "id: $id\n" else "") + "event: $name\ndata: ").toByteArray() + data + "\n\n".toByteArray()
    }
}
