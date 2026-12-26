package com.artifact.visor.core

import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okio.Buffer
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/** A server for tests: each request goes to [handler], and is kept in [requests]. */
class FixtureServer(private val handler: (Request) -> MockResponse) : AutoCloseable {
    /** [query] is without `?`; [path] has none. */
    class Request(val path: String, val query: String, private val recorded: RecordedRequest) {
        fun header(name: String): String? = recorded.getHeader(name)
    }

    private val server = MockWebServer()
    val requests = CopyOnWriteArrayList<Request>()
    val base: String get() = "http://127.0.0.1:${server.port}"

    init {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val target = request.path ?: ""
                val req = Request(target.substringBefore('?'), target.substringAfter('?', ""), request)
                requests.add(req)
                return handler(req)
            }
        }
        server.start(InetAddress.getByName("127.0.0.1"), 0)
    }

    override fun close() = server.shutdown()

    companion object {
        fun json(status: Int, body: String = "{}", headers: Map<String, String> = emptyMap()): MockResponse =
            MockResponse().setResponseCode(status).setHeader("Content-Type", "application/json").setBody(body)
                .apply { headers.forEach { (k, v) -> setHeader(k, v) } }

        fun event(name: String, json: String, id: String? = null): String =
            (id?.let { "id: $it\n" } ?: "") + "event: $name\ndata: ${json.replace("\n", "")}\n\n"

        /** A stream that sends [text], then nothing, and stays open until the server stops. */
        fun heldStream(text: String): MockResponse = stream(text).setHeader("Content-Length", "1000000")

        /** A stream that sends [text] and ends [seconds] later. */
        fun endingStream(text: String, seconds: Long): MockResponse {
            val sent = text.toByteArray().size.toLong()
            return stream("$text: end\n").throttleBody(sent, seconds, TimeUnit.SECONDS)
        }

        private fun stream(text: String) =
            MockResponse().setBody(Buffer().writeUtf8(text)).setHeader("Content-Type", "text/event-stream")
    }
}

/**
 * Serves an [ActivityFeed] over HTTP, as the Mac's ingest server does for Swift's tests.
 * MockWebServer can't write to a response after returning it, which a live stream needs.
 */
class FeedServer(private val feed: ActivityFeed) : AutoCloseable {
    private val listener = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
    private val sockets = CopyOnWriteArrayList<Socket>()
    val base: String get() = "http://127.0.0.1:${listener.localPort}"

    init {
        feed.startWatching()
        thread(isDaemon = true) {
            try {
                while (true) {
                    val s = listener.accept()
                    sockets.add(s)
                    thread(isDaemon = true) { s.use(::answer) }
                }
            } catch (_: IOException) {
                // Closed.
            }
        }
    }

    private fun answer(s: Socket) {
        val reader = s.getInputStream().bufferedReader()
        val target = reader.readLine()?.split(" ")?.getOrNull(1) ?: return
        val headers = generateSequence { reader.readLine()?.ifEmpty { null } }
            .associate { it.substringBefore(':').lowercase() to it.substringAfter(':').trim() }
        val out = s.getOutputStream()
        fun head(status: Int, more: String) = "HTTP/1.1 $status X\r\nConnection: close\r\n$more\r\n".toByteArray()
        when (target.substringBefore('?')) {
            "/.well-known/activity" -> {
                val body = feed.descriptor().encoded()
                out.write(head(200, "Content-Length: ${body.size}\r\n") + body)
            }
            "/activity/v1/events" -> {
                out.write(head(200, "Content-Type: text/event-stream\r\n"))
                val done = CountDownLatch(1)
                val write = { bytes: ByteArray ->
                    try {
                        out.write(bytes)
                        out.flush()
                        true
                    } catch (_: IOException) {
                        done.countDown()
                        false
                    }
                }
                feed.subscribe(headers["last-event-id"], ActivityFeed.Subscriber(write, done::countDown, scope = "all"))
                done.await()
            }
            else -> out.write(head(404, "Content-Length: 0\r\n"))
        }
    }

    override fun close() {
        feed.closeAll()
        listener.close()
        sockets.forEach { it.close() }
    }
}
