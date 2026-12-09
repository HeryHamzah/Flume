import Foundation
import Network
import OSLog

/// Loopback-only HTTP IPC server (`127.0.0.1`) receiving rich download payloads
/// (URL, filename, cookies/headers) and health checks from browser extensions.
actor LocalIPCServer {
    static let defaultPort: UInt16 = 49152
    private static let maxBodyBytes = 256 * 1024

    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    private var continuations: [UUID: AsyncStream<BrowserHandoffPayload>.Continuation] = [:]

    func payloadStream() -> AsyncStream<BrowserHandoffPayload> {
        let id = UUID()
        return AsyncStream { continuation in
            continuation.onTermination = { @Sendable _ in
                Task { await self.removeContinuation(id: id) }
            }
            self.continuations[id] = continuation
        }
    }

    private func removeContinuation(id: UUID) {
        continuations.removeValue(forKey: id)
    }

    func start(port: UInt16 = LocalIPCServer.defaultPort) async throws {
        stop()

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host("127.0.0.1"),
            port: NWEndpoint.Port(rawValue: port) ?? .any
        )

        let listener = try NWListener(using: params)
        self.listener = listener

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            /// Synchronizes one-shot continuation resumption across `NWListener.stateUpdateHandler` callbacks via `NSLock`.
            final class ResumeGate: @unchecked Sendable {
                private let lock = NSLock()
                private var resumed = false
                func claim() -> Bool {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !resumed else { return false }
                    resumed = true
                    return true
                }
            }
            let gate = ResumeGate()

            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if let assigned = listener.port?.rawValue {
                        Task { await self?.setAssignedPort(assigned) }
                    }
                    if gate.claim() {
                        continuation.resume()
                    }
                case .failed(let error):
                    if gate.claim() {
                        continuation.resume(throwing: error)
                    }
                case .cancelled:
                    if gate.claim() {
                        continuation.resume(throwing: CancellationError())
                    }
                default:
                    break
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                Task { await self?.handleConnection(connection) }
            }

            listener.start(queue: DispatchQueue(label: "com.rillport.ipc", qos: .userInitiated))
        }

        RillportLog.network.info("LocalIPCServer listening on 127.0.0.1:\(self.port, privacy: .public)")
    }

    func stop() {
        listener?.cancel()
        listener = nil
        port = 0
    }

    private func setAssignedPort(_ port: UInt16) {
        self.port = port
    }

    private func emit(_ payload: BrowserHandoffPayload) {
        for continuation in continuations.values {
            continuation.yield(payload)
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: DispatchQueue(label: "com.rillport.ipc.conn", qos: .userInitiated))
        receiveHTTPRequest(on: connection, accumulated: Data())
    }

    private func receiveHTTPRequest(on connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }

            var buffer = accumulated
            if let data {
                buffer.append(data)
            }

            if buffer.count > Self.maxBodyBytes + 16 * 1024 {
                Task { await self.sendResponse(on: connection, status: "413 Payload Too Large", body: "{\"error\":\"payload too large\"}") }
                return
            }

            if let separatorRange = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = buffer[..<separatorRange.lowerBound]
                let bodyStart = separatorRange.upperBound
                let headerText = String(decoding: headerData, as: UTF8.self)
                let contentLength = Self.parseContentLength(headerText)

                if buffer.count - bodyStart >= contentLength {
                    let bodyData = buffer[bodyStart..<(bodyStart + contentLength)]
                    Task {
                        await self.routeRequest(headerText: headerText, body: Data(bodyData), on: connection)
                    }
                    return
                }
            }

            if isComplete {
                connection.cancel()
                return
            }

            Task {
                await self.receiveHTTPRequest(on: connection, accumulated: buffer)
            }
        }
    }

    private func routeRequest(headerText: String, body: Data, on connection: NWConnection) async {
        let lines = headerText.components(separatedBy: "\r\n")
        let requestLine = lines.first ?? ""
        let parts = requestLine.split(separator: " ")
        let method = parts.first.map(String.init) ?? ""
        let path = parts.dropFirst().first.map(String.init) ?? ""
        let headers = Self.parseHeaders(lines.dropFirst())
        let origin = headers["origin"]
        let allowedOrigin = origin.flatMap { Self.isAllowedExtensionOrigin($0) ? $0 : nil }

        if method == "OPTIONS" {
            if origin != nil, allowedOrigin == nil {
                sendResponse(on: connection, status: "403 Forbidden", body: "{\"error\":\"forbidden origin\"}")
                return
            }
            sendResponse(on: connection, status: "204 No Content", body: "", allowedOrigin: allowedOrigin)
            return
        }

        if method == "GET" && path == "/health" {
            if origin != nil, allowedOrigin == nil {
                sendResponse(on: connection, status: "403 Forbidden", body: "{\"error\":\"forbidden origin\"}")
                return
            }
            sendResponse(
                on: connection,
                status: "200 OK",
                body: "{\"app\":\"Rillport\",\"status\":\"ok\",\"port\":\(port)}",
                allowedOrigin: allowedOrigin
            )
            return
        }

        if method == "POST" && path == "/v1/download" {
            guard let allowedOrigin, headers["x-rillport-extension"] == "1" else {
                RillportLog.network.warning("Rejected unauthorized IPC download request")
                sendResponse(on: connection, status: "403 Forbidden", body: "{\"error\":\"forbidden origin\"}")
                return
            }
            do {
                let decoded = try JSONDecoder().decode(BrowserHandoffPayload.self, from: body)
                guard CategoryRouter.validateHTTPURL(decoded.url.absoluteString) != nil else {
                    sendResponse(
                        on: connection,
                        status: "400 Bad Request",
                        body: "{\"error\":\"invalid url\"}",
                        allowedOrigin: allowedOrigin
                    )
                    return
                }
                let sanitizedName = decoded.filename.map { ResumeStore.sanitizeFilename($0) }
                let payload = BrowserHandoffPayload(
                    url: decoded.url,
                    filename: sanitizedName,
                    headers: decoded.headers,
                    sourcePageURL: decoded.sourcePageURL,
                    kind: decoded.kind
                )
                emit(payload)
                RillportLog.network.info("IPC accepted download handoff for \(payload.url.lastPathComponent, privacy: .public)")
                sendResponse(
                    on: connection,
                    status: "202 Accepted",
                    body: "{\"accepted\":true}",
                    allowedOrigin: allowedOrigin
                )
            } catch {
                sendResponse(
                    on: connection,
                    status: "400 Bad Request",
                    body: "{\"error\":\"invalid json\"}",
                    allowedOrigin: allowedOrigin
                )
            }
            return
        }

        sendResponse(on: connection, status: "404 Not Found", body: "{\"error\":\"not found\"}", allowedOrigin: allowedOrigin)
    }

    private func sendResponse(on connection: NWConnection, status: String, body: String, allowedOrigin: String? = nil) {
        let bodyData = Data(body.utf8)
        var headerLines = [
            "HTTP/1.1 \(status)",
            "Content-Type: application/json; charset=utf-8",
            "Content-Length: \(bodyData.count)"
        ]
        if let allowedOrigin {
            headerLines.append("Access-Control-Allow-Origin: \(allowedOrigin)")
            headerLines.append("Vary: Origin")
        }
        headerLines.append(contentsOf: [
            "Access-Control-Allow-Methods: GET, POST, OPTIONS",
            "Access-Control-Allow-Headers: Content-Type, X-Rillport-Extension",
            "Connection: close",
            "",
            ""
        ])
        let headers = headerLines.joined(separator: "\r\n")

        var responseData = Data(headers.utf8)
        responseData.append(bodyData)
        connection.send(content: responseData, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    /// Only browser extension origins are permitted to call the local IPC server.
    static func isAllowedExtensionOrigin(_ origin: String) -> Bool {
        let lower = origin.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allowedPrefixes = ["chrome-extension://", "moz-extension://", "safari-web-extension://"]
        guard let prefix = allowedPrefixes.first(where: { lower.hasPrefix($0) }) else {
            return false
        }
        let remainder = lower.dropFirst(prefix.count)
        return !remainder.isEmpty && !remainder.contains("/") && !remainder.contains(" ")
    }

    private static func parseHeaders(_ lines: ArraySlice<String>) -> [String: String] {
        var result: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty {
                result[name] = value
            }
        }
        return result
    }

    private static func parseContentLength(_ headerText: String) -> Int {
        for line in headerText.components(separatedBy: "\r\n") {
            let lower = line.lowercased()
            if lower.hasPrefix("content-length:") {
                let value = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                return max(0, Int(value) ?? 0)
            }
        }
        return 0
    }
}
