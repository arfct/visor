package com.artifact.visor.core

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Dispatcher
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import java.io.EOFException
import java.io.IOException
import java.net.ConnectException
import java.net.SocketException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.time.Instant
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlin.random.Random
import kotlin.time.Duration.Companion.seconds

/** One Server-Sent Events message (protocol 5.4). */
data class SSEEvent(
    val id: String? = null,
    val event: String,
    val data: String,
    /** The `retry:` field, in milliseconds. */
    val retry: Int? = null,
)

/**
 * Line-at-a-time SSE parser (WHATWG "Server-sent events"): `data:` lines join with `\n`, a blank
 * line ends an event, lines starting with `:` are comments. Not thread-safe.
 */
class SSEParser {
    private var id: String? = null
    private var event = ""
    private var data = ArrayList<String>()
    private var retry: Int? = null
    private var sawField = false

    /** Feeds one line, without its line ending. Returns an event when the line ends one. */
    fun feed(line: String): SSEEvent? {
        if (line.isEmpty()) {
            val ev = when {
                !sawField -> null
                data.isEmpty() -> if (retry != null && id == null) SSEEvent(event = "", data = "", retry = retry) else null
                else -> SSEEvent(id, event.ifEmpty { "message" }, data.joinToString("\n"), retry)
            }
            id = null
            event = ""
            data = ArrayList()
            retry = null
            sawField = false
            return ev
        }
        if (line.startsWith(":")) return null
        val field = line.substringBefore(":")
        val value = line.substringAfter(":", "").removePrefix(" ")
        sawField = true
        when (field) {
            "id" -> id = value
            "event" -> event = value
            "data" -> data.add(value)
            "retry" -> retry = value.toIntOrNull()
        }
        return null
    }
}

/**
 * Makes one request and gives [read] the response, on OkHttp's thread; cancelling the coroutine
 * cancels the call. [timeout] is an idle limit, as `URLRequest.timeoutInterval` is: it restarts
 * with every byte.
 */
internal suspend fun <T> OkHttpClient.fetch(request: Request, timeout: Double, read: (Response) -> T): T {
    val ms = (timeout * 1000).coerceIn(1.0, Int.MAX_VALUE.toDouble()).toLong()
    val client = newBuilder().connectTimeout(ms, TimeUnit.MILLISECONDS).readTimeout(ms, TimeUnit.MILLISECONDS)
        .writeTimeout(ms, TimeUnit.MILLISECONDS).callTimeout(0, TimeUnit.MILLISECONDS).build()
    val call = client.newCall(request)
    return suspendCancellableCoroutine { cont ->
        cont.invokeOnCancellation { call.cancel() }
        call.enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) = cont.resumeWithException(e)
            override fun onResponse(call: Call, response: Response) {
                val result = runCatching { response.use(read) }
                result.fold({ cont.resume(it) }, { cont.resumeWithException(it) })
            }
        })
    }
}

/**
 * Subscribes to one activity server (protocol section 5): reads the descriptor, holds the event
 * stream with resume, and falls back to snapshot polling, or to a pre-v1 board's `/api/fleet`.
 * Items land in the store on path `remote:<id>`.
 *
 * Thread-safe. The loop runs on background threads, so the store's observers are called there.
 */
class ActivitySource private constructor(
    val config: VisorConfig.Source,
    /** The server's base URL. An `HttpUrl` with no path prints a trailing slash. */
    val base: HttpUrl,
    /** The base URL with one trailing slash, which relative references resolve against. */
    private val refBase: HttpUrl,
    private val store: ActivityStore,
    private val session: OkHttpClient,
    private val now: () -> Instant,
) {
    val path: String get() = "remote:${config.id}"

    /** Seconds disconnected before the server's items are dropped (5.6). */
    @Volatile var staleAfter: Double = 120.0

    /** Multiplies every wait, so tests run quickly. */
    @Volatile var timeScale: Double = 1.0

    /** What the client is doing, for tests and logs. */
    enum class Mode { starting, stream, snapshot, legacy, stopped }

    private val lock = ReentrantLock()
    private var task: Job? = null
    private var _mode = Mode.starting
    private var _cursor: String? = null
    private var _origin: String? = null
    private var disconnectedAt: Instant? = null
    private var heartbeat = 15.0
    private var etag: String? = null

    val mode: Mode get() = lock.withLock { _mode }

    /** The id of the last event applied. */
    val cursor: String? get() = lock.withLock { _cursor }

    /** The server's origin id, from its descriptor. */
    val originID: String? get() = lock.withLock { _origin }

    fun start() {
        lock.withLock { if (task == null) task = CoroutineScope(SupervisorJob() + Dispatchers.IO).launch { run() } }
    }

    fun stop() {
        lock.withLock {
            task?.cancel()
            task = null
            _mode = Mode.stopped
        }
    }

    /**
     * Fetches the server's snapshot once into the store, without starting the loop. For a widget,
     * which gets a few seconds to draw and can't hold a stream. Throws when there is none.
     */
    suspend fun fetchOnce() {
        val r = request(url(snapshotRef(fetchDescriptor()), scopeQuery))
        val data = session.fetch(r, 10.0) { if (it.code == 200) it.body!!.bytes() else throw Failure.http(it.code, null) }
        applySnapshot(data)
        connected()
    }

    /** Drops the server's items once it has been unreachable for [staleAfter] (5.6). */
    fun checkStale() {
        val since = lock.withLock { disconnectedAt } ?: return
        if (now().timeIntervalSince(since) >= staleAfter) store.removePath(path)
    }

    // The loop

    /** What went wrong with a server, for [fetchOnce]'s caller. */
    sealed class Failure(message: String) : Exception(message) {
        class http(val code: Int, val retryAfter: Double?) : Failure("HTTP $code")
        class notServer : Failure("not an activity server")
        class badResponse(message: String) : Failure(message)
    }

    private suspend fun run() {
        var attempt = 0
        while (currentCoroutineContext().isActive) {
            var wait = 0.0
            val started = now()
            var sawHello = false
            try {
                val descriptor = fetchDescriptor()
                lock.withLock { _origin = descriptor["origin"]?.get("id")?.stringValue }
                setHeartbeat(descriptor)
                if ("events" in (strings(descriptor["capabilities"]) ?: emptyList())) {
                    setMode(Mode.stream)
                    try {
                        stream(endpoint(descriptor, "events") ?: "activity/v1/events") { sawHello = true }
                    } catch (e: Failure.http) {
                        if (e.code != 404 && e.code != 501) throw e
                        setMode(Mode.snapshot)
                        pollSnapshot(snapshotRef(descriptor))
                    }
                } else {
                    setMode(Mode.snapshot)
                    pollSnapshot(snapshotRef(descriptor))
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Failure.notServer) {
                if (legacyFleet()) continue
                disconnected("not an activity server")
                attempt = 0
                sleep(300.0)
                continue
            } catch (e: Failure.http) {
                when (e.code) {
                    400 -> {
                        disconnected("bad request; check the source's config")
                        return sleep(Double.POSITIVE_INFINITY)
                    }
                    401, 403 -> {
                        disconnected("unauthorized")
                        sleep(60.0)
                        continue
                    }
                    else -> {
                        disconnected("HTTP ${e.code}")
                        wait = e.retryAfter ?: 0.0
                    }
                }
            } catch (e: Exception) {
                currentCoroutineContext().ensureActive()
                disconnected(describe(e))
            }
            if (sawHello && now().timeIntervalSince(started) >= 30) attempt = 0
            val backoff = backoff(attempt)
            attempt += 1
            sleep(maxOf(wait, backoff))
        }
    }

    private fun setMode(m: Mode) = lock.withLock { _mode = m }

    private fun setHeartbeat(obj: JSONValue) {
        val hb = obj["heartbeat"]?.numberValue ?: return
        if (hb > 0) lock.withLock { heartbeat = hb }
    }

    private fun connected() {
        lock.withLock { disconnectedAt = null }
        store.setStatus(SourceStatus(config.id, SourceStatus.Health.ok, lastOK = now(), kind = "activity"))
    }

    private fun disconnected(message: String) {
        val last = store.status(config.id)?.lastOK
        lock.withLock { if (disconnectedAt == null) disconnectedAt = now() }
        store.setStatus(SourceStatus(config.id, SourceStatus.Health.unavailable, message, last, "activity"))
        checkStale()
    }

    /** Sleeps in steps of at most a second, checking the stale window as it goes. */
    private suspend fun sleep(seconds: Double) {
        var left = seconds * timeScale
        while (left > 0) {
            val step = minOf(left, maxOf(timeScale, 0.05))
            delay(step.seconds)
            left -= step
            checkStale()
        }
    }

    // Requests

    internal fun url(ref: String, query: List<URLQueryItem> = emptyList()): HttpUrl {
        val u = refBase.resolve(ref) ?: throw Failure.badResponse("unreadable endpoint")
        if (query.isEmpty()) return u
        val b = u.newBuilder()
        for (q in query) b.addEncodedQueryParameter(URLComponents.encode(q.name), q.value?.let { URLComponents.encode(it) })
        return b.build()
    }

    private fun request(u: HttpUrl, extra: Map<String, String> = emptyMap()): Request {
        val r = Request.Builder().url(u)
        for ((k, v) in config.headers ?: emptyMap()) r.header(k, v)
        config.token?.let { r.header("Authorization", "Bearer $it") }
        for ((k, v) in extra) r.header(k, v)
        return r.build()
    }

    /** `scope` when not `all`, and every extended state this client knows (3.4), always. */
    internal val scopeQuery: List<URLQueryItem>
        get() = (if (config.scope == "all") emptyList() else listOf(URLQueryItem("scope", config.scope))) +
            URLQueryItem("states", acceptedStates)

    /** One of the descriptor's `endpoints`, which count only when all of them are strings. */
    private fun endpoint(descriptor: JSONValue, name: String): String? {
        val all = (descriptor["endpoints"] as? JSONValue.object_)?.value ?: return null
        return if (all.values.all { it is JSONValue.string }) all[name]?.stringValue else null
    }

    private fun snapshotRef(descriptor: JSONValue) = endpoint(descriptor, "snapshot") ?: "activity/v1/snapshot"

    private suspend fun fetchDescriptor(): JSONValue {
        val data = session.fetch(request(url(".well-known/activity")), 10.0) {
            when (it.code) {
                200 -> it.body!!.bytes()
                404 -> throw Failure.notServer()
                else -> throw Failure.http(it.code, retryAfter(it))
            }
        }
        val obj = JSONValue.parse(data)
        if (obj?.get("protocol")?.stringValue != "activity") throw Failure.notServer()
        val versions = (obj["versions"] as? JSONValue.array)?.value?.map { it.numberValue }
        val shared = versions != null && versions.all { it != null && it == Math.rint(it) } && 1.0 in versions
        if (!shared) throw Failure.badResponse("no shared version")
        return obj
    }

    // Stream

    private suspend fun stream(ref: String, onHello: () -> Unit) {
        val headers = buildMap {
            put("Accept", "text/event-stream")
            cursor?.let { put("Last-Event-ID", it) }
        }
        val r = request(url(ref, scopeQuery), headers)
        val job = currentCoroutineContext()
        // The request's idle timeout is the liveness rule: no bytes for 3 heartbeats closes it.
        session.fetch(r, 3 * lock.withLock { heartbeat }) { response ->
            if (response.code != 200) throw Failure.http(response.code, retryAfter(response))
            val parser = SSEParser()
            val source = response.body!!.source()
            while (true) {
                val end = source.indexOf('\n'.code.toByte())
                if (end < 0) break
                val line = source.readUtf8(end).removeSuffix("\r")
                source.skip(1)
                job.ensureActive()
                val ev = parser.feed(line) ?: continue
                if (apply(ev)) onHello()
            }
        }
        throw Failure.badResponse("stream ended")
    }

    /** Applies one event. Returns true for `hello`. Throws for `bye`, so the caller reconnects. */
    internal fun apply(ev: SSEEvent): Boolean {
        val data = ev.data.toByteArray()
        val obj = JSONValue.parse(data) ?: JSONValue.null_
        when (ev.event) {
            "hello" -> {
                setHeartbeat(obj)
                readOrigin(obj)
                recordOriginNames(obj)
                connected()
            }
            "snapshot" -> applySnapshot(data)
            "upsert" -> store.upsert(items(data), defaultSource = "", path = path)
            "remove" -> {
                val keys = objects(obj["items"]).mapNotNull { k ->
                    val s = k["source"]?.stringValue
                    val i = k["id"]?.stringValue
                    if (s == null || i == null) null else ActivityItem.key(k["origin"]?.stringValue ?: originID ?: "", s, i)
                }
                store.remove(keys = keys, path = path)
            }
            "directory" -> ActivityDirectory.Patch.fromJSON(obj)?.let { store.mergeDirectory(resolve(it), path) }
            "status" -> {
                recordOriginNames(obj)
                for (o in objects(obj["origins"])) {
                    if ((o["gone"] as? JSONValue.bool)?.value == true) o["id"]?.stringValue?.let { store.removeOrigin(it, path) }
                }
            }
            "bye" -> throw Failure.http(503, obj["retry"]?.numberValue)
            else -> {} // ping, and types this client does not know
        }
        if (!ev.id.isNullOrEmpty()) lock.withLock { _cursor = ev.id }
        return ev.event == "hello"
    }

    private fun readOrigin(obj: JSONValue) {
        obj["origin"]?.get("id")?.stringValue?.let { lock.withLock { _origin = it } }
    }

    private fun applySnapshot(data: ByteArray) {
        val obj = JSONValue.parse(data) ?: throw VisorJSON.DecodeError("not JSON")
        obj["cursor"]?.stringValue?.let { lock.withLock { _cursor = it } }
        readOrigin(obj)
        recordOriginNames(obj)
        val directory = obj["directory"]?.let(ActivityDirectory::fromJSON)?.let(::resolve)
        store.replacePath(path, items(data), directory ?: ActivityDirectory())
    }

    /** Keeps the names a message gives its origin and the origins it relays, for row labels. */
    private fun recordOriginNames(obj: JSONValue) {
        for (o in listOfNotNull(obj["origin"]) + objects(obj["origins"])) {
            val id = o["id"]?.stringValue ?: continue
            o["name"]?.stringValue?.let { store.setOriginName(it, id) }
        }
    }

    /**
     * Items from `{"items": [...]}`, with the server's origin where one is missing, and relative
     * references resolved against the base URL (5.8).
     */
    internal fun items(from: ByteArray): List<ActivityItem> {
        val fallback = originID ?: ""
        return VisorJSON.decodeItems(from).map { resolve(if (it.origin.isEmpty()) it.copy(origin = fallback) else it) }
    }

    private fun ref(s: String?): String? =
        if (s.isNullOrEmpty() || "://" in s || s.startsWith("data:")) s else refBase.resolve(s)?.toString() ?: s

    internal fun resolve(item: ActivityItem): ActivityItem = item.copy(
        icon = item.icon?.resolved(refBase),
        url = ref(item.url),
        webURL = ref(item.webURL),
        links = item.links?.map { ActivityItem.Link(it.label, ref(it.url) ?: it.url) },
    )

    private fun resolve(p: ActivityDirectory.Project) =
        p.copy(icon = p.icon?.resolved(refBase), symbol = p.symbol?.resolved(refBase), url = ref(p.url))

    private fun resolve(p: ActivityDirectory.Person) = p.copy(avatar = p.avatar?.resolved(refBase))

    private fun resolve(d: ActivityDirectory) =
        ActivityDirectory(d.projects.mapValues { resolve(it.value) }, d.people.mapValues { resolve(it.value) })

    private fun resolve(d: ActivityDirectory.Patch) = ActivityDirectory.Patch(
        d.projects?.mapValues { e -> e.value?.let(::resolve) },
        d.people?.mapValues { e -> e.value?.let(::resolve) },
    )

    // Fallbacks

    /** Conditional GETs of the snapshot, at least 5 seconds apart (5.3). Returns only by throwing. */
    private suspend fun pollSnapshot(ref: String): Nothing {
        while (true) {
            val headers = lock.withLock { etag }?.let { mapOf("If-None-Match" to it) } ?: emptyMap()
            val fresh = session.fetch(request(url(ref, scopeQuery), headers), 10.0) {
                when (it.code) {
                    200 -> it.body!!.bytes() to it.header("ETag")
                    304 -> null
                    else -> throw Failure.http(it.code, retryAfter(it))
                }
            }
            if (fresh != null) {
                applySnapshot(fresh.first)
                lock.withLock { etag = fresh.second }
            }
            connected()
            sleep(maxOf(5.0, config.interval))
        }
    }

    /**
     * A board without v1 (section 10): `<base>/api/fleet` read with the multiplexer adapter on a
     * 5 second poll. Returns false when that isn't a board either; otherwise loops until the fleet
     * stops answering, then returns true so the descriptor is tried again.
     */
    private suspend fun legacyFleet(): Boolean {
        var first = true
        while (true) {
            try {
                val data = session.fetch(request(url("api/fleet")), 10.0) { if (it.code == 200) it.body!!.bytes() else throw Failure.notServer() }
                val items = MultiplexerAdapter.items(data).map { resolveLegacy(it).copy(source = config.id) }
                setMode(Mode.legacy)
                store.replacePath(path, items)
                connected()
                first = false
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                currentCoroutineContext().ensureActive()
                if (first) return false
                disconnected(describe(e))
                return true
            }
            sleep(maxOf(5.0, config.interval))
        }
    }

    /** The adapter gives root-relative icon paths; resolve them against the base URL. */
    private fun resolveLegacy(i: ActivityItem): ActivityItem {
        val icon = i.icon
        return resolve(if (icon != null && icon.url.startsWith("/")) i.copy(icon = icon.copy(url = icon.url.drop(1))) else i)
    }

    companion object {
        /** The client used when none is given. Each stream holds a call open, so the per-host limit is raised. */
        val defaultSession: OkHttpClient by lazy {
            OkHttpClient.Builder().dispatcher(Dispatcher().apply { maxRequestsPerHost = 64 }).build()
        }

        /** Null when the config's `url` isn't an http or https address. */
        operator fun invoke(
            config: VisorConfig.Source,
            store: ActivityStore,
            session: OkHttpClient = defaultSession,
            now: () -> Instant = ::currentDate,
        ): ActivitySource? {
            val s = config.url.trimEnd('/')
            val base = s.toHttpUrlOrNull() ?: return null
            return ActivitySource(config, base, "$s/".toHttpUrlOrNull() ?: return null, store, session, now)
        }

        /** 1, 2, 4, 8, 16, then 30 seconds, each varied by plus or minus 20 percent (5.6). */
        internal fun backoff(attempt: Int): Double {
            val steps = doubleArrayOf(1.0, 2.0, 4.0, 8.0, 16.0, 30.0)
            return steps[minOf(attempt, steps.size - 1)] * Random.nextDouble(0.8, 1.2)
        }

        internal val acceptedStates = ActivityFeed.extendedStates.joinToString(",") { it.rawValue }

        internal fun retryAfter(r: Response?): Double? = r?.header("Retry-After")?.toDoubleOrNull()

        /** A short reason for the status line. Never the text of an error that may quote a header. */
        internal fun describe(e: Throwable): String = when (e) {
            is VisorJSON.DecodeError -> e.description
            is Failure -> e.message ?: "failed"
            is SocketTimeoutException -> "timed out"
            is ConnectException -> "connection refused"
            is UnknownHostException -> "host not found"
            is SocketException, is EOFException -> "connection lost"
            is IllegalArgumentException -> "a header or the token has a character HTTP can't carry"
            is IOException -> if (e.message?.startsWith("unexpected end of stream") == true) "connection lost" else e.message ?: "failed"
            else -> e.message ?: e.javaClass.simpleName
        }

        /** Swift's `as? [[String: Any]]`: the list when every entry is an object, else nothing. */
        private fun objects(v: JSONValue?): List<JSONValue> =
            (v as? JSONValue.array)?.value?.takeIf { l -> l.all { it is JSONValue.object_ } } ?: emptyList()

        private fun strings(v: JSONValue?): List<String>? =
            (v as? JSONValue.array)?.value?.takeIf { l -> l.all { it is JSONValue.string } }?.mapNotNull { it.stringValue }
    }
}
