import Foundation
import Network

/// Loopback-only HTTP/1.1 listener for the usage API on `127.0.0.1:6736`. Starts with
/// the app; when the port is already taken the feature is silently disabled for the session
/// (matching the original app). At most 16 requests are served concurrently — beyond that a
/// connection gets `503 {"error":"server_busy"}` immediately.
@MainActor
final class LocalUsageServer {
    static let port: UInt16 = 6736
    private static let maxConcurrentConnections = 16
    private static let headLimit = 8192
    private static let requestDeadline = Duration.seconds(10)

    private let state: @MainActor () -> LocalUsageAPI.State
    /// Read only for a POST: it reads a login file, and a GET doesn't need it.
    private let defaultLogins: @MainActor () -> [String: LocalUsageAPI.DefaultLogin]
    private let pushLimits: @MainActor (LocalLimitsPush.Request) -> Set<String>?
    private let queue = DispatchQueue(label: "openusage.local-api")
    private let requestedPort: UInt16
    private var listener: NWListener?
    private var activeConnections = 0

    /// The port the listener holds once it is ready. With `port: 0`, the system picks a free one.
    var boundPort: UInt16? { listener?.port?.rawValue }

    /// - Parameter port: `LocalUsageServer.port` in the app; tests pass 0 so they never clash with a
    ///   running app.
    init(
        port: UInt16 = LocalUsageServer.port,
        state: @escaping @MainActor () -> LocalUsageAPI.State,
        defaultLogins: @escaping @MainActor () -> [String: LocalUsageAPI.DefaultLogin],
        pushLimits: @escaping @MainActor (LocalLimitsPush.Request) -> Set<String>?
    ) {
        self.requestedPort = port
        self.state = state
        self.defaultLogins = defaultLogins
        self.pushLimits = pushLimits
    }

    func start() {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: "127.0.0.1",
            port: NWEndpoint.Port(rawValue: requestedPort)!
        )

        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            AppLog.info(.localAPI, "disabled: \(error.localizedDescription)")
            return
        }

        listener.stateUpdateHandler = { state in
            if case .failed(let error) = state {
                // Most commonly the port is already in use — silently disable for this session.
                AppLog.info(.localAPI, "disabled: \(error.localizedDescription)")
            }
        }
        listener.newConnectionHandler = { connection in
            Task { @MainActor [weak self] in
                self?.accept(connection)
            }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    /// Cancels the listener. The port frees only once the cancel completes, a moment later, so a
    /// restart on the same fixed port right away can fail; tests use `port: 0`.
    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        guard activeConnections < Self.maxConcurrentConnections else {
            Self.send(LocalUsageAPI.busy, over: connection)
            return
        }
        activeConnections += 1
        // A client that stops sending would hold its slot for good. Cancelling ends the pending read with
        // an error, which frees the slot; on a connection that already answered, it does nothing.
        Task {
            try? await Task.sleep(for: Self.requestDeadline)
            connection.cancel()
        }
        receiveHead(connection, buffered: Data())
    }

    /// Reads until the end of the request head (`\r\n\r\n`). GET/OPTIONS bodies are irrelevant, so the
    /// head is all the router needs; a POST goes on to read its body.
    private func receiveHead(_ connection: NWConnection, buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.headLimit) { data, _, isComplete, error in
            Task { @MainActor [weak self] in
                guard let self else {
                    connection.cancel()
                    return
                }
                var buffered = buffered
                if let data {
                    buffered.append(data)
                }
                if let headEnd = buffered.range(of: Data("\r\n\r\n".utf8)) {
                    let head = String(data: buffered[..<headEnd.lowerBound], encoding: .utf8) ?? ""
                    let (method, path) = Self.parseRequestLine(head)
                    if method == "POST", LocalLimitsPush.accepts(path: path) {
                        self.receiveBody(connection, head: head, buffered: Data(buffered[headEnd.upperBound...]))
                    } else {
                        self.finish(connection, with: self.route(head: head))
                    }
                } else if error != nil || isComplete || buffered.count >= Self.headLimit {
                    self.finish(connection, with: nil)
                } else {
                    self.receiveHead(connection, buffered: buffered)
                }
            }
        }
    }

    /// Reads exactly `Content-Length` bytes, refusing a body over `LocalLimitsPush.maxBodyBytes`.
    private func receiveBody(_ connection: NWConnection, head: String, buffered: Data) {
        guard let length = Self.parseHeaders(head)["content-length"].flatMap(Int.init), length >= 0 else {
            finish(connection, with: LocalUsageAPI.error(411, "length_required"))
            return
        }
        guard length <= LocalLimitsPush.maxBodyBytes else {
            finish(connection, with: LocalLimitsPush.bodyTooLarge)
            return
        }
        guard buffered.count < length else {
            finish(connection, with: routePush(head: head, body: buffered.prefix(length)))
            return
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: length - buffered.count) { data, _, isComplete, error in
            Task { @MainActor [weak self] in
                guard let self else {
                    connection.cancel()
                    return
                }
                let buffered = buffered + (data ?? Data())
                if buffered.count >= length {
                    self.finish(connection, with: self.routePush(head: head, body: buffered))
                } else if error != nil || isComplete {
                    self.finish(connection, with: nil)
                } else {
                    self.receiveBody(connection, head: head, buffered: buffered)
                }
            }
        }
    }

    private func routePush(head: String, body: Data) -> LocalUsageAPI.Response {
        let path = Self.parseRequestLine(head).path
        AppLog.debug(.localAPI, "POST \(path)")
        var state = state()
        state.defaultLogins = defaultLogins()
        let parsed = LocalLimitsPush.parse(
            path: path, headers: Self.parseHeaders(head), body: body, state: state, now: state.generatedAt
        )
        switch parsed {
        case .rejected(let response):
            return response
        case .request(let request):
            guard let applied = pushLimits(request) else { return LocalLimitsPush.noSnapshot }
            return LocalLimitsPush.response(requested: Set(request.limits.keys), applied: applied)
        }
    }

    private func route(head: String) -> LocalUsageAPI.Response {
        let (method, path) = Self.parseRequestLine(head)
        // Path is secret-free (the loopback API serves only normalized usage); Debug-only.
        AppLog.debug(.localAPI, "\(method) \(path)")
        return LocalUsageAPI.respond(method: method, path: path, state: state())
    }

    /// Parse the HTTP request line into `(method, path)`. Tolerates an empty/malformed head: a
    /// request that begins with `\r\n\r\n`, or carries invalid UTF-8 (decoded to `""` at the call
    /// site), yields no request line — which must route to a normal `404` rather than trap. The
    /// previous `head.split(...)[0]` force-index crashed the whole `@MainActor` menu-bar process on
    /// any such loopback payload. `nonisolated` + pure so it's unit-testable without the listener.
    /// Header fields by lowercase name. A repeated field keeps its last value.
    nonisolated static func parseHeaders(_ head: String) -> [String: String] {
        var headers: [String: String] = [:]
        for line in head.split(separator: "\r\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return headers
    }

    nonisolated static func parseRequestLine(_ head: String) -> (method: String, path: String) {
        guard let requestLine = head.split(separator: "\r\n", maxSplits: 1).first else {
            return ("", "/")
        }
        let parts = requestLine.split(separator: " ")
        let method = parts.indices.contains(0) ? String(parts[0]) : ""
        let path = parts.indices.contains(1) ? String(parts[1]) : "/"
        return (method, path)
    }

    private func finish(_ connection: NWConnection, with response: LocalUsageAPI.Response?) {
        activeConnections -= 1
        if let response {
            Self.send(response, over: connection)
        } else {
            connection.cancel()
        }
    }

    private nonisolated static func send(_ response: LocalUsageAPI.Response, over connection: NWConnection) {
        let reason: String = switch response.status {
        case 200: "OK"
        case 204: "No Content"
        case 400: "Bad Request"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 409: "Conflict"
        case 411: "Length Required"
        case 413: "Content Too Large"
        case 415: "Unsupported Media Type"
        case 503: "Service Unavailable"
        default: "OK"
        }
        var head = "HTTP/1.1 \(response.status) \(reason)\r\n"
        head += "Access-Control-Allow-Origin: *\r\n"
        head += "Access-Control-Allow-Methods: GET, OPTIONS\r\n"
        head += "Access-Control-Allow-Headers: Content-Type\r\n"
        head += "Connection: close\r\n"
        if let body = response.body {
            head += "Content-Type: application/json\r\n"
            head += "Content-Length: \(body.count)\r\n\r\n"
            connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in
                connection.cancel()
            })
        } else {
            head += "Content-Length: 0\r\n\r\n"
            connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }
}
