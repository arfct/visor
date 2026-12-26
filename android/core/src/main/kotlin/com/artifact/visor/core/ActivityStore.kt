package com.artifact.visor.core

import java.text.Collator
import java.time.Instant
import java.util.UUID
import java.util.concurrent.Executor
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/** Whether a source answered the last time Visor asked or heard from it. */
data class SourceStatus(
    val id: String,
    val health: Health = Health.unknown,
    val message: String? = null,
    val lastOK: Instant? = null,
    /** What the status is about: `push`, `poll`, `activity`, `provider`. */
    val kind: String? = null,
) {
    /**
     * `ok`, `unavailable` and `unknown` describe sources; `absent` and `disabled` describe local
     * providers whose tool is missing or that the config turns off (protocol 4.1).
     */
    enum class Health { ok, unavailable, unknown, absent, disabled }

    /**
     * Whether settings list this source. A provider for a tool that isn't installed (`absent`) or
     * is turned off (`disabled`) is left out.
     */
    val listed: Boolean get() = !(kind == "provider" && (health == Health.absent || health == Health.disabled))
}

/**
 * Holds every path's observations of items and picks one per key.
 *
 * Thread-safe: any member can be called from any thread. Observers may be called on any thread
 * too. One given an executor runs there; one without runs on the thread that changed the store,
 * after the lock is released, so it can read the store but should be quick. Swift defaults to the
 * main queue; an Android app passes its main executor or posts to a flow.
 *
 * A *path* is one way items reach Visor: `local` (the push API and local providers), `poll:<id>`
 * (a legacy poll source) or `remote:<id>` (an activity server). The same key seen on several paths
 * is shown once, chosen by protocol section 7: local first, then the shortest `via`, then the
 * newest `updated_at`.
 */
class ActivityStore(origin: String = OriginID.system, private val now: () -> Instant = ::currentDate) {
    private val lock = ReentrantLock()
    private val paths = HashMap<String, Map<String, ActivityItem>>()
    private val directories = HashMap<String, ActivityDirectory>()
    private val statuses = HashMap<String, SourceStatus>()

    /** When the push API last received each local item, by key. Such items age from receipt, not from `updated_at`. */
    private val received = HashMap<String, Instant>()
    private val observers = LinkedHashMap<UUID, Pair<Executor?, () -> Unit>>()
    private var _origin = origin

    /**
     * The `updatedAt` of each unread item when it was read here, by key. An unread item shows
     * without its dot while it has no newer update.
     */
    private val readAt = HashMap<String, Instant>()

    /** The error each cleared item had when it was cleared here, by key ([errorMark]). */
    private var cleared: Map<String, String> = emptyMap()
    private val originNames = HashMap<String, String>()

    /** Given the cleared errors after each change, on the caller's thread, to keep them across launches. */
    @Volatile var onCleared: ((Map<String, String>) -> Unit)? = null

    /** Finished items (done, failed, cancelled) drop off after this many seconds without an update. */
    @Volatile var finishedTTL: Double = 30.0 * 60

    /** Any other item drops off after this many seconds without an update. */
    @Volatile var staleTTL: Double = 6.0 * 60 * 60

    /** This device's origin id, given to items that arrive without one. */
    var origin: String
        get() = lock.withLock { _origin }
        set(value) = lock.withLock { _origin = value }

    /** Marks an unread item read: it shows without `unread` until its source updates it again. */
    fun markRead(item: ActivityItem) {
        if (item.unread) mutate { readAt[item.key] = item.updatedAt }
    }

    /**
     * Hides a blocked or failed item from the panel until it changes state or fails again. Its
     * source isn't told.
     */
    fun clearError(item: ActivityItem) {
        if (!clearable(item)) return
        val saved = lock.withLock {
            if (cleared.size >= clearedLimit) {
                // Those no longer held go first.
                cleared = cleared.filterKeys { k -> paths.values.any { k in it } }
            }
            cleared = cleared + (item.key to errorMark(item))
            cleared
        }
        onCleared?.invoke(saved)
        mutate {}
    }

    /** Puts back the errors cleared in an earlier launch. */
    fun restoreCleared(saved: Map<String, String>) = mutate { cleared = saved.toMap() }

    /** Records the display name a server gave an origin (`origin.name`, `origins[].name`). */
    fun setOriginName(name: String, id: String) {
        if (id.isNotEmpty() && name.isNotEmpty()) lock.withLock { originNames[id] = name }
    }

    /** An origin's display name: the one its server gave, else its id capitalized. */
    fun originName(id: String): String =
        lock.withLock { originNames[id] } ?: (id.take(1).uppercase() + id.drop(1))

    /** The machine an item comes from, by name, when that isn't this one; null for a local item. */
    fun elsewhere(item: ActivityItem): String? = if (isLocal(item)) null else originName(item.origin)

    /** Whether [item] was observed on this device: its origin is this one's, or it has none. */
    fun isLocal(item: ActivityItem): Boolean = item.origin.isEmpty() || item.origin == origin

    /** Calls [fn] after each change: on [on], or without one on whichever thread made the change. */
    fun observe(on: Executor? = null, fn: () -> Unit): UUID {
        val id = UUID.randomUUID()
        lock.withLock { observers[id] = on to fn }
        return id
    }

    fun removeObserver(id: UUID) {
        lock.withLock { observers.remove(id) }
    }

    // Writing

    /**
     * Replaces everything one source holds on a path. Items are forced to that source.
     * [pushed]: the items came through the push API, and age from now rather than `updated_at`.
     */
    fun replace(source: String, with: List<ActivityItem>, path: String = localPath, pushed: Boolean = false) = mutateIf {
        val old = paths[path] ?: emptyMap()
        val p = old.filterTo(LinkedHashMap()) { it.value.source != source }
        for (i in with) {
            val item = placed(i, source)
            p[item.key] = item
        }
        paths[path] = p
        if (pushed) for (item in p.values) if (item.source == source) received[item.key] = now()
        pruneReceived()
        p != old
    }

    /**
     * Adds or updates items; an item without a source gets [defaultSource], without an origin this
     * device's. Observers are not told when every item equals the one held. [pushed]: the items
     * came through the push API, and age from now rather than `updated_at`.
     */
    fun upsert(newItems: List<ActivityItem>, defaultSource: String, path: String = localPath, pushed: Boolean = false) = mutateIf {
        val p = LinkedHashMap(paths[path] ?: emptyMap())
        var changed = false
        for (i in newItems) {
            val item = placed(i, i.source.ifEmpty { defaultSource })
            if (p.put(item.key, item) != item) changed = true
            if (pushed) {
                // An unchanged item that had aged out comes back, so observers must hear of it.
                val r = received[item.key]
                if (r != null && expired(item, now(), r)) changed = true
                received[item.key] = now()
            }
        }
        paths[path] = p
        changed
    }

    /** When the push API last received the local item [key], if it came that way. */
    fun receivedAt(key: String): Instant? = lock.withLock { received[key] }

    /** Replaces everything held on a path: a remote server's snapshot. */
    fun replacePath(path: String, with: List<ActivityItem>, directory: ActivityDirectory? = null) = mutate {
        paths[path] = with.map { placed(it, it.source) }.associateBy { it.key }
        if (directory != null) directories[path] = directory
    }

    /** Removes keys from a path. Unknown keys are ignored. */
    fun remove(keys: List<String>, path: String) = mutate {
        paths[path]?.let {
            paths[path] = it - keys.toSet()
            pruneReceived()
        }
    }

    /** Drops a path's items and directory. */
    fun removePath(path: String) = mutate {
        paths.remove(path)
        directories.remove(path)
    }

    /** Removes items of one origin from a path (a `status` event with `gone: true`). */
    fun removeOrigin(origin: String, path: String) = mutate {
        paths[path]?.let { p -> paths[path] = p.filterValues { it.origin != origin } }
    }

    /** Removes a source's items, or one of them, from a path. Returns how many went. */
    fun remove(source: String, id: String? = null, path: String = localPath): Int {
        var n = 0
        mutate {
            paths[path]?.let { p ->
                val kept = p.filterValues { !(it.source == source && (id == null || it.id == id)) }
                n = p.size - kept.size
                paths[path] = kept
                pruneReceived()
            }
        }
        return n
    }

    fun setDirectory(d: ActivityDirectory, path: String) = mutate { directories[path] = d }

    fun mergeDirectory(patch: ActivityDirectory.Patch, path: String) = mutate {
        directories[path] = (directories[path] ?: ActivityDirectory()).merge(patch)
    }

    fun setStatus(status: SourceStatus) = mutate { statuses[status.id] = status }

    fun removeStatus(source: String) = mutate { statuses.remove(source) }

    // Reading

    fun status(source: String): SourceStatus? = lock.withLock { statuses[source] }

    val allStatuses: List<SourceStatus> get() = lock.withLock { statuses.values.sortedBy { it.id } }

    /** The items one path holds, unfiltered. */
    fun items(inPath: String): List<ActivityItem> = lock.withLock { paths[inPath]?.values?.toList() ?: emptyList() }

    fun item(key: String): ActivityItem? = visible().firstOrNull { it.key == key }

    /** The directory pushed to this device. */
    fun localDirectory(): ActivityDirectory = lock.withLock { directories[localPath] ?: ActivityDirectory() }

    /** Every directory merged; the local path's entries win over remote ones. */
    fun directory(): ActivityDirectory = lock.withLock {
        var d = ActivityDirectory()
        for ((p, dir) in directories.toSortedMap()) if (p != localPath) d = d.merge(dir)
        directories[localPath]?.let { d = d.merge(it) }
        d
    }

    /**
     * Items worth showing, one per key, in the order of section 3, then newest first. [paths]
     * limits the answer to those paths: `setOf(ActivityStore.localPath)` is what this device
     * observes itself.
     */
    fun visible(paths: Set<String>? = null): List<ActivityItem> {
        val t = now()
        val read: Map<String, Instant>
        val chosen = lock.withLock {
            read = HashMap(readAt)
            val best = LinkedHashMap<String, Observed>()
            for ((path, items) in this.paths) {
                if (paths != null && path !in paths) continue
                val local = path == localPath
                val governed = path.startsWith("remote:")
                for ((key, item) in items) {
                    if (!governed && expired(item, t, if (local) received[key] else null)) continue
                    val cur = best[key]
                    if (cur == null || prefer(item, local, cur.item, cur.local)) best[key] = Observed(item, local)
                }
            }
            dropPolledCopies(best.values.toList(), _origin)
        }
        return mergeSameAs(chosen).map { item ->
            val r = read[item.key]
            if (item.unread && r != null && r >= item.updatedAt) item.copy(unread = false) else item
        }.sortedWith(compareBy<ActivityItem> { it.state.rank }.then(newest))
    }

    /**
     * Items worth showing, in [sort]'s order. With [pinnedFirst], pinned items lead: those with a
     * `pinIndex` by it, then the rest, [sort]'s order deciding ties. Without it a pin moves
     * nothing. Errors cleared here are left out.
     */
    fun visible(sort: ActivitySort, pinnedFirst: Boolean = true): List<ActivityItem> {
        val gone = lock.withLock { cleared }
        val here = origin
        val order = when (sort) {
            ActivitySort.status -> compareBy<ActivityItem>({ ActivitySort.statusGroup(it) }, { it.origin.isNotEmpty() && it.origin != here })
            ActivitySort.recency -> compareBy<ActivityItem> { 0 }
            ActivitySort.source -> compareBy<ActivityItem>({ it.source.lowercase() }, { it.state.rank })
        }.then(newest)
        val pins = compareBy<ActivityItem>({ !it.pinned }, { it.pinIndex ?: Int.MAX_VALUE })
        return visible().filter { !(clearable(it) && gone[it.key] == errorMark(it)) }
            .sortedWith(if (pinnedFirst) pins.then(order) else order)
    }

    /** Items that are running, waiting or need a person. */
    val activeCount: Int get() = visible().count { it.state.isActive }

    /** Call under the lock. */
    private fun placed(item: ActivityItem, source: String): ActivityItem {
        val origin = item.origin.ifEmpty { _origin }
        return if (item.source == source && item.origin == origin) item else item.copy(source = source, origin = origin)
    }

    /**
     * Section 2.4: `ttl` when given, else 30 minutes for finished items and 6 hours for the rest.
     * A pushed item ages from when it was last received ([since]), not from `updated_at`.
     */
    private fun expired(item: ActivityItem, at: Instant, since: Instant?): Boolean =
        at.timeIntervalSince(since ?: item.updatedAt) >= (item.ttl ?: if (item.state.isTerminal) finishedTTL else staleTTL)

    /** Drops receipt times of keys the local path no longer holds. Call under the lock. */
    private fun pruneReceived() {
        val held = paths[localPath] ?: emptyMap()
        received.keys.removeAll { it !in held }
    }

    private fun mutate(body: () -> Unit) = mutateIf { body(); true }

    /** Runs [body] under the lock and tells observers when it returns true. */
    private fun mutateIf(body: () -> Boolean) {
        val fns = lock.withLock { if (body()) observers.values.toList() else emptyList() }
        for ((executor, fn) in fns) if (executor != null) executor.execute(fn) else fn()
    }

    internal data class Observed(val item: ActivityItem, val local: Boolean)

    companion object {
        const val localPath = "local"

        /** How many cleared errors are kept. */
        internal const val clearedLimit = 500

        private val newest = compareByDescending<ActivityItem> { it.updatedAt }.thenBy { it.key }

        /**
         * Whether a person can clear the item from the panel: a `blocked` or `failed` one. What
         * waits for an answer (`needs_input`, `user_action`) stays, and so does a pinned item.
         */
        fun clearable(item: ActivityItem): Boolean =
            (item.state == ActivityItem.State.blocked || item.state == ActivityItem.State.failed) && !item.pinned

        /**
         * Names one failure of an item: its state and reason, and when it entered them. A source
         * that doesn't send `state_since` gives its last update instead.
         */
        internal fun errorMark(item: ActivityItem): String =
            "${item.state.rawValue}/${item.reason ?: ""}/${(item.stateSince ?: item.updatedAt).timeIntervalSince1970.toLong()}"

        /**
         * A poll of a machine's board names every item after the poll source, so an item its
         * activity server also sends has two keys. The server's copy is shown; the polled one
         * returns if the server goes away.
         */
        internal fun dropPolledCopies(items: List<Observed>, here: String): List<ActivityItem> {
            val served = items.filter { !it.local }.mapTo(HashSet()) { it.item.origin to it.item.id }
            return items.filter { !it.local || it.item.origin == here || (it.item.origin to it.item.id) !in served }.map { it.item }
        }

        /**
         * Section 3.5: an item naming another with `same_as` is shown in its place. Fields it lacks
         * come from the hidden item, and the state that comes first in display order wins, with its
         * item's `reason`, `ask` and `detail`. `same_as` does not nest: a hidden item's own
         * `same_as` is not followed.
         */
        internal fun mergeSameAs(items: List<ActivityItem>): List<ActivityItem> {
            if (items.none { it.sameAs != null }) return items
            val byKey = items.associateBy { it.key }
            val hidden = HashSet<String>()
            val merged = HashMap<String, ActivityItem>()
            for (item in items) {
                val s = item.sameAs ?: continue
                val target = ActivityItem.key(item.origin, s.source, s.id)
                val other = byKey[target]
                if (target == item.key || other == null || item.key in hidden) continue
                hidden.add(target)
                merged[item.key] = merge(item, other)
            }
            return items.mapNotNull { if (it.key in hidden) null else merged[it.key] ?: it }
        }

        internal fun merge(shown: ActivityItem, hiding: ActivityItem): ActivityItem {
            val filled = ActivityItem.fromJSON(JSONValue.object_((hiding.toJSON().value - "same_as") + shown.toJSON().value))
            // State, reason, ask and detail travel together from whichever item is more urgent.
            val lead = if (hiding.state.rank < shown.state.rank) hiding else shown
            return filled.copy(
                origin = shown.origin,
                state = lead.state,
                reason = lead.reason,
                ask = lead.ask,
                detail = lead.detail,
                stateSince = lead.stateSince ?: filled.stateSince,
                // Pinned when either is, at the lower index either gives.
                pin = if (shown.pinned || hiding.pinned) ActivityItem.Pin(listOfNotNull(shown.pinIndex, hiding.pinIndex).minOrNull()) else null,
            )
        }

        /** Section 7: a local observation, then the shortest `via`, then the newest `updated_at`. */
        internal fun prefer(a: ActivityItem, la: Boolean, b: ActivityItem, lb: Boolean): Boolean {
            if (la != lb) return la
            val va = a.via?.size ?: 0
            val vb = b.via?.size ?: 0
            return if (va != vb) va < vb else a.updatedAt > b.updatedAt
        }
    }
}

/** The orders the list can take. [name] is the raw value to store. */
enum class ActivitySort(val title: String) {
    /** In [statusGroup] order, this device's items before other machines' within a group, then newest first. */
    status("Status"),
    /** Newest first, wherever it runs. */
    recency("Recency"),
    /** By source name, then in state order, then newest first. */
    source("Source");

    val rawValue: String get() = name

    companion object {
        val allCases: List<ActivitySort> get() = entries
        fun fromRawValue(raw: String): ActivitySort? = entries.firstOrNull { it.name == raw }

        /**
         * The Status sort's groups, first to last: 0 ready (finished or stopped, and unread),
         * 1 blocked (a user action, needs input, blocked, failed), 2 next (`waiting`: the next move
         * is a person's), 3 working (running, queued), 4 idle (idle, done, cancelled).
         */
        fun statusGroup(item: ActivityItem): Int = when (item.state) {
            ActivityItem.State.userAction, ActivityItem.State.needsInput, ActivityItem.State.blocked, ActivityItem.State.failed -> 1
            ActivityItem.State.running, ActivityItem.State.queued -> 3
            ActivityItem.State.waiting -> if (item.unread) 0 else 2
            ActivityItem.State.idle, ActivityItem.State.done, ActivityItem.State.cancelled -> if (item.unread) 0 else 4
        }
    }
}

/** Which items the list leaves out. A pinned item is always shown. */
data class ActivityFilter(
    /** Leave out completed items. On unless turned off. */
    val hideCompleted: Boolean = true,
    /** List CI runs (`kind: run`, or source `ci`). Off unless turned on. */
    val showCI: Boolean = false,
    /** Show background tasks ([isBackground]), in the list and on the strip. Off unless turned on. */
    val showBackground: Boolean = false,
    /** List only items whose `people` holds this person id. Null lists everyone's. */
    val person: String? = null,
) {
    /** A person the list can be filtered to: an id from some item's `people`, and the name to show. */
    data class Person(val id: String, val name: String, val agent: Boolean = false)

    /**
     * Whether [item] may light the strip. Only background tasks are kept off it; the other filters
     * are the list's alone.
     */
    fun lights(item: ActivityItem): Boolean = item.pinned || showBackground || !isBackground(item)

    fun keeps(item: ActivityItem): Boolean = item.pinned || (
        lights(item) && !(hideCompleted && item.state in completed) &&
            (person == null || person in (item.people ?: emptyList())) && (showCI || !isCI(item)))

    fun apply(items: List<ActivityItem>): List<ActivityItem> = items.filter(::keeps)

    companion object {
        /** The states a finished task ends in: done, and cancelled (which falls back to done, 3.4). */
        val completed: Set<ActivityItem.State> = setOf(ActivityItem.State.done, ActivityItem.State.cancelled)

        /**
         * The kinds that run on their own, with no conversation to open: scheduled jobs, and the
         * subagents, delegations and processes another item started.
         */
        val backgroundKinds: Set<String> = setOf("job", "subagent", "delegation", "process")

        /** The states a background task is shown in all the same: it needs someone, or it failed. */
        val surfacing: Set<ActivityItem.State> = setOf(
            ActivityItem.State.userAction, ActivityItem.State.needsInput, ActivityItem.State.blocked, ActivityItem.State.failed,
        )

        /**
         * Everyone in the items' `people`, once each, named from the directory (else by id),
         * people before agents, then by name.
         */
        fun people(items: List<ActivityItem>, directory: ActivityDirectory): List<Person> {
            val collator = Collator.getInstance().apply { strength = Collator.SECONDARY }
            return items.flatMap { it.people ?: emptyList() }.filter { it.isNotEmpty() }.distinct().map { id ->
                val entry = directory.people[id]
                Person(id, entry?.name?.ifEmpty { null } ?: id, entry?.agent ?: false)
            }.sortedWith(compareBy<Person> { it.agent }.thenComparing({ it.name }, collator))
        }

        /**
         * The people a source's items can be shown for: those the directory names who aren't
         * agents. `people` can hold other ids too, such as an issue's.
         */
        fun users(items: List<ActivityItem>, directory: ActivityDirectory): List<Person> =
            people(items, directory).filter { !it.agent && it.id in directory.people }

        /** Whether [item] is a CI run. */
        fun isCI(item: ActivityItem): Boolean = item.kind == "run" || item.source == "ci"

        /** Whether [item] is a background task that needs no one. */
        fun isBackground(item: ActivityItem): Boolean = item.kind in backgroundKinds && item.state !in surfacing
    }
}
