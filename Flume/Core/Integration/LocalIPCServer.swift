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

            listener.start(queue: DispatchQueue(label: "com.flume.ipc", qos: .userInitiated))
        }

        FlumeLog.network.info("LocalIPCServer listening on 127.0.0.1:\(self.port, privacy: .public)")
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
        connection.start(queue: DispatchQueue(label: "com.flume.ipc.conn", qos: .userInitiated))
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

        if method == "OPTIONS" {
            sendResponse(on: connection, status: "204 No Content", body: "")
            return
        }

        if method == "GET" && path == "/health" {
            sendResponse(
                on: connection,
                status: "200 OK",
                body: "{\"app\":\"Flume\",\"status\":\"ok\",\"port\":\(port)}"
            )
            return
        }

        if method == "POST" && path == "/v1/download" {
            do {
                let payload = try JSONDecoder().decode(BrowserHandoffPayload.self, from: body)
                guard CategoryRouter.validateHTTPURL(payload.url.absoluteString) != nil else {
                    sendResponse(on: connection, status: "400 Bad Request", body: "{\"error\":\"invalid url\"}")
                    return
                }
                emit(payload)
                FlumeLog.network.info("IPC accepted download handoff for \(payload.url.lastPathComponent, privacy: .public)")
                sendResponse(on: connection, status: "202 Accepted", body: "{\"accepted\":true}")
            } catch {
                sendResponse(on: connection, status: "400 Bad Request", body: "{\"error\":\"invalid json\"}")
            }
            return
        }

        sendResponse(on: connection, status: "404 Not Found", body: "{\"error\":\"not found\"}")
    }

    private func sendResponse(on connection: NWConnection, status: String, body: String) {
        let bodyData = Data(body.utf8)
        let headers = [
            "HTTP/1.1 \(status)",
            "Content-Type: application/json; charset=utf-8",
            "Content-Length: \(bodyData.count)",
            "Access-Control-Allow-Origin: *",
            "Access-Control-Allow-Methods: GET, POST, OPTIONS",
            "Access-Control-Allow-Headers: Content-Type",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")

        var responseData = Data(headers.utf8)
        responseData.append(bodyData)
        connection.send(content: responseData, completion: .contentProcessed { _ in
            connection.cancel()
        })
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
