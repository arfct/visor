import Foundation

/// A WebSocket as `PaseoDaemonClient` needs it. Tests supply their own.
public protocol PaseoTransport: AnyObject {
    /// Opens the socket. `onOpen` gets the host that actually answered; `onText` each text frame;
    /// `onClose` once, with a reason that holds no secret.
    func open(onOpen: @escaping (String?) -> Void, onText: @escaping (String) -> Void, onClose: @escaping (String) -> Void)
    func send(_ text: String)
    func close()
}

/// One daemon connection kept up: hello, list and subscribe, ping every 10 s (the client's own
/// keep-alive, not a poll), and reconnect with backoff (1 s doubling to 60 s) when the socket
/// drops. A password rejection stops it: retrying a wrong password only feeds the daemon's
/// throttle. Every frame goes through `PaseoWire`'s allow-list on its way out.
public final class PaseoDaemonClient: @unchecked Sendable {
    public enum Status: Equatable, Sendable {
        case connecting
        case live
        /// The socket is down; `retryIn` seconds to the next attempt.
        case down(String, retryIn: TimeInterval)
        /// The daemon refused the hello; no retry until restarted.
        case rejected(String)
    }

    public let endpoint: PaseoWire.Endpoint
    private let queue: DispatchQueue
    private let makeTransport: (URL) -> PaseoTransport
    private let onAgents: ([String: PaseoDaemonSession.Agent]) -> Void
    private let onStatus: (Status) -> Void
    private let clientID: String

    private var transport: PaseoTransport?
    private var session: PaseoDaemonSession?
    private var ping: DispatchSourceTimer?
    private var retry: DispatchWorkItem?
    private var backoff: TimeInterval = 1
    private var generation = 0
    private var running = false
    public static let maxBackoff: TimeInterval = 60

    /// Every frame refused by the allow-list, by key; tests read it.
    public private(set) var refused: [String] = []

    public init(endpoint: PaseoWire.Endpoint, queue: DispatchQueue,
                clientID: String = "visor-" + UUID().uuidString.prefix(8).lowercased(),
                makeTransport: ((URL) -> PaseoTransport)? = nil,
                onAgents: @escaping ([String: PaseoDaemonSession.Agent]) -> Void,
                onStatus: @escaping (Status) -> Void) {
        self.endpoint = endpoint; self.queue = queue; self.clientID = clientID
        self.makeTransport = makeTransport ?? { URLSessionPaseoTransport(url: $0) }
        self.onAgents = onAgents; self.onStatus = onStatus
    }

    /// Call on `queue`.
    public func start() {
        guard !running else { return }
        running = true
        connect()
    }

    /// Call on `queue`.
    public func stop() {
        running = false
        generation += 1
        retry?.cancel(); retry = nil
        ping?.cancel(); ping = nil
        transport?.close(); transport = nil
        session = nil
    }

    private func connect() {
        guard running else { return }
        generation += 1
        let gen = generation
        let s = PaseoDaemonSession(clientID: clientID, password: endpoint.password)
        session = s
        let t = makeTransport(endpoint.url)
        transport = t
        onStatus(.connecting)
        t.open(onOpen: { [weak self] host in
            self?.queue.async { self?.opened(gen, answeredBy: host) }
        }, onText: { [weak self] text in
            self?.queue.async { self?.received(gen, text) }
        }, onClose: { [weak self] why in
            self?.queue.async { self?.closed(gen, why) }
        })
    }

    private func opened(_ gen: Int, answeredBy host: String?) {
        guard gen == generation, let s = session else { return }
        // The password goes only to the host named in the URL (redirects are refused below; this
        // also catches a transport that followed one anyway).
        if let host, host.lowercased() != endpoint.host.lowercased() {
            fail(gen, "answered by a different host; not sending the password")
            return
        }
        guard let hello = try? s.opened() else { return }
        transport?.send(hello)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + PaseoWire.pingInterval, repeating: PaseoWire.pingInterval)
        timer.setEventHandler { [weak self] in
            guard let self, gen == self.generation else { return }
            self.send(PaseoWire.ping())
        }
        timer.resume()
        ping?.cancel(); ping = timer
    }

    private func received(_ gen: Int, _ text: String) {
        guard gen == generation, let s = session else { return }
        for out in s.receive(text) {
            switch out {
            case .send(let frames): frames.forEach { sendChecked($0) }
            case .agents(let a): onAgents(a)
            case .phase(.live): backoff = 1; onStatus(.live)
            case .phase(.rejected(let why)):
                running = false
                ping?.cancel(); ping = nil
                transport?.close(); transport = nil
                onStatus(.rejected(why))
            case .phase: break
            }
        }
    }

    private func closed(_ gen: Int, _ why: String) {
        guard gen == generation else { return }
        fail(gen, why)
    }

    private func fail(_ gen: Int, _ why: String) {
        ping?.cancel(); ping = nil
        transport?.close(); transport = nil
        session = nil
        generation += 1
        guard running else { return }
        let wait = backoff
        backoff = min(backoff * 2, Self.maxBackoff)
        onStatus(.down(why, retryIn: wait))
        let w = DispatchWorkItem { [weak self] in self?.connect() }
        retry = w
        queue.asyncAfter(deadline: .now() + wait, execute: w)
    }

    /// Sends a frame if the allow-list lets it out; otherwise records the refusal and drops it.
    @discardableResult
    public func send(_ frame: [String: Any]) -> Bool {
        do { sendRaw(try PaseoWire.encode(frame)); return true } catch {
            refused.append(PaseoWire.key(frame) ?? "?")
            return false
        }
    }

    private func sendChecked(_ text: String) {
        do { try PaseoWire.check(text); sendRaw(text) } catch { refused.append("?") }
    }

    private func sendRaw(_ text: String) { transport?.send(text) }
}

/// `URLSessionWebSocketTask`, refusing every redirect so the hello (and the password in it) can
/// only reach the host in the URL.
public final class URLSessionPaseoTransport: NSObject, PaseoTransport, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let url: URL
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var onOpen: ((String?) -> Void)?
    private var onText: ((String) -> Void)?
    private var onClose: ((String) -> Void)?
    private var closedOnce = false
    private let lock = NSLock()

    public init(url: URL) { self.url = url }

    public func open(onOpen: @escaping (String?) -> Void, onText: @escaping (String) -> Void, onClose: @escaping (String) -> Void) {
        self.onOpen = onOpen; self.onText = onText; self.onClose = onClose
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.urlCredentialStorage = nil
        cfg.timeoutIntervalForRequest = 15
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        session = s
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        let t = s.webSocketTask(with: req)
        t.maximumMessageSize = 16 << 20
        task = t
        t.resume()
        receive()
    }

    private func receive() {
        task?.receive { [weak self] r in
            guard let self else { return }
            switch r {
            case .success(.string(let s)): self.onText?(s); self.receive()
            case .success(.data(let d)): self.onText?(String(decoding: d, as: UTF8.self)); self.receive()
            case .success: self.receive()
            case .failure(let e): self.finish(Self.describe(e))
            }
        }
    }

    public func send(_ text: String) {
        task?.send(.string(text)) { [weak self] e in if let e { self?.finish(Self.describe(e)) } }
    }

    public func close() {
        lock.withLock { closedOnce = true }
        task?.cancel(with: .goingAway, reason: nil)
        session?.invalidateAndCancel()
        task = nil; session = nil
    }

    private func finish(_ why: String) {
        let first = lock.withLock { () -> Bool in defer { closedOnce = true }; return !closedOnce }
        guard first else { return }
        onClose?(why)
        session?.invalidateAndCancel()
    }

    /// Error text without the URL (which could carry a query the user put in it).
    static func describe(_ e: Error) -> String {
        let n = e as NSError
        if n.domain == NSURLErrorDomain {
            switch n.code {
            case NSURLErrorCannotConnectToHost: return "daemon not reachable"
            case NSURLErrorTimedOut: return "timed out"
            case NSURLErrorCannotFindHost: return "host not found"
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost: return "network lost"
            case NSURLErrorBadServerResponse: return "not a WebSocket endpoint"
            case NSURLErrorCancelled: return "closed"
            default: return "connection failed (\(n.code))"
            }
        }
        return "closed"
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        onOpen?(webSocketTask.currentRequest?.url?.host ?? webSocketTask.originalRequest?.url?.host)
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                           didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        finish("closed by daemon (\(closeCode.rawValue))")
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
        finish("redirected; not following")
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(error.map(Self.describe) ?? "closed")
    }
}
