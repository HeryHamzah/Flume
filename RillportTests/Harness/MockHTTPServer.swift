import CryptoKit
import Foundation
import Network

/// Deterministic byte payload generator and SHA-256 helper for offline download tests.
enum MockPayload {
    /// Generates repeatable pseudo-random bytes from a fixed 64-bit seed using SplitMix64.
    /// Using a deterministic PRNG avoids storing large binary fixtures in git while keeping
    /// byte patterns non-trivial enough to catch offset/assembly bugs.
    static func deterministic(size: Int, seed: UInt64 = 0x464C_554D_45) -> Data {
        guard size > 0 else { return Data() }
        var state = seed
        var buffer = Data(count: size)
        buffer.withUnsafeMutableBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var offset = 0
            while offset < size {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                z = z ^ (z >> 31)
                let chunk = min(8, size - offset)
                withUnsafeBytes(of: z.littleEndian) { word in
                    for i in 0..<chunk {
                        base[offset + i] = word[i]
                    }
                }
                offset += chunk
            }
        }
        return buffer
    }

    static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Configuration for a single mock HTTP endpoint served by `MockHTTPServer`.
struct MockRoute: Sendable {
    var data: Data
    var etag: String?
    var supportsRanges: Bool
    var contentDispositionFilename: String?
    var redirectLocation: String?
    var dropAfterBytes: Int?
    var chunkDelay: Duration?
    var chunkSize: Int
    /// Optional status codes returned for the first N requests before serving normal responses.
    var transientStatusSequence: [Int]
    var omitAcceptRangesOnHead: Bool
    var explicitAcceptRangesNone: Bool
    var rejectCookieOrAuthHeader: Bool

    init(
        data: Data = Data(),
        etag: String? = nil,
        supportsRanges: Bool = true,
        contentDispositionFilename: String? = nil,
        redirectLocation: String? = nil,
        dropAfterBytes: Int? = nil,
        chunkDelay: Duration? = nil,
        chunkSize: Int = 16_384,
        transientStatusSequence: [Int] = [],
        omitAcceptRangesOnHead: Bool = false,
        explicitAcceptRangesNone: Bool = false,
        rejectCookieOrAuthHeader: Bool = false
    ) {
        self.data = data
        self.etag = etag
        self.supportsRanges = supportsRanges
        self.contentDispositionFilename = contentDispositionFilename
        self.redirectLocation = redirectLocation
        self.dropAfterBytes = dropAfterBytes
        self.chunkDelay = chunkDelay
        self.chunkSize = max(1, chunkSize)
        self.transientStatusSequence = transientStatusSequence
        self.omitAcceptRangesOnHead = omitAcceptRangesOnHead
        self.explicitAcceptRangesNone = explicitAcceptRangesNone
        self.rejectCookieOrAuthHeader = rejectCookieOrAuthHeader
    }
}

/// Parsed subset of an incoming HTTP/1.1 request.
struct HTTPRequestHead: Sendable {
    let method: String
    let path: String
    let headers: [String: String]
}

/// Planned HTTP response instructions executed by the connection writer.
struct HTTPResponsePlan: Sendable {
    let headerBytes: Data
    let body: Data
    let dropAfterBytes: Int?
    let chunkDelay: Duration?
    let chunkSize: Int
}

/// Deterministic local HTTP/1.1 test server backed by `Network.NWListener` on `127.0.0.1`.
actor MockHTTPServer {
    private var listener: NWListener?
    private var routes: [String: MockRoute] = [:]
    private var requestCounts: [String: Int] = [:]
    private var activeConnections = 0
    private var peakConnections = 0
    private let queue = DispatchQueue(label: "com.rillport.tests.mock-http")

    func start() async throws -> URL {
        if let listener, let port = listener.port {
            return URL(string: "http://127.0.0.1:\(port.rawValue)")!
        }

        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let newListener = try NWListener(using: parameters)

        let listenerQueue = self.queue
        let boundPort: NWEndpoint.Port = try await withCheckedThrowingContinuation { continuation in
            /// Serialized on `listenerQueue` via `NWListener.start(queue:)`, so `resumed` is never accessed concurrently.
            final class ResumeBox: @unchecked Sendable {
                var resumed = false
            }
            let box = ResumeBox()

            newListener.stateUpdateHandler = { state in
                guard !box.resumed else { return }
                switch state {
                case .ready:
                    if let port = newListener.port {
                        box.resumed = true
                        continuation.resume(returning: port)
                    }
                case .failed(let error):
                    box.resumed = true
                    continuation.resume(throwing: error)
                case .cancelled:
                    box.resumed = true
                    continuation.resume(throwing: CancellationError())
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                guard let server = self else {
                    connection.cancel()
                    return
                }
                MockConnectionRunner.run(connection: connection, queue: listenerQueue, server: server)
            }

            newListener.start(queue: listenerQueue)
        }

        self.listener = newListener
        return URL(string: "http://127.0.0.1:\(boundPort.rawValue)")!
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    func register(path: String, route: MockRoute) {
        routes[normalizedPath(path)] = route
    }

    func updateETag(path: String, etag: String?) {
        let key = normalizedPath(path)
        routes[key]?.etag = etag
    }

    func updateDropAfterBytes(path: String, dropAfterBytes: Int?) {
        let key = normalizedPath(path)
        routes[key]?.dropAfterBytes = dropAfterBytes
    }

    func requestCount(for path: String) -> Int {
        requestCounts[normalizedPath(path)] ?? 0
    }

    func peakConcurrentConnections() -> Int {
        peakConnections
    }

    func connectionStarted() {
        activeConnections += 1
        peakConnections = max(peakConnections, activeConnections)
    }

    func connectionFinished() {
        activeConnections = max(0, activeConnections - 1)
    }

    func planResponse(for request: HTTPRequestHead) -> HTTPResponsePlan {
        let path = normalizedPath(request.path)
        let requestIndex = requestCounts[path, default: 0]
        requestCounts[path] = requestIndex + 1

        guard let route = routes[path] else {
            return makeTextPlan(status: "404 Not Found", body: Data("Not Found".utf8))
        }

        if requestIndex < route.transientStatusSequence.count {
            let code = route.transientStatusSequence[requestIndex]
            return makeTextPlan(status: "\(code) Error", body: Data())
        }

        if let redirectLocation = route.redirectLocation {
            var lines = [
                "HTTP/1.1 302 Found",
                "Location: \(redirectLocation)",
                "Content-Length: 0",
                "Connection: close"
            ]
            lines.append("")
            lines.append("")
            let headerData = Data(lines.joined(separator: "\r\n").utf8)
            return HTTPResponsePlan(
                headerBytes: headerData,
                body: Data(),
                dropAfterBytes: nil,
                chunkDelay: nil,
                chunkSize: route.chunkSize
            )
        }

        if route.rejectCookieOrAuthHeader,
           request.headers["cookie"] != nil || request.headers["authorization"] != nil
        {
            return makeTextPlan(status: "401 Unauthorized", body: Data("Unauthorized".utf8))
        }

        let totalSize = route.data.count
        var statusLine = "HTTP/1.1 200 OK"
        var responseBody = request.method == "HEAD" ? Data() : route.data
        var extraHeaders: [String] = []

        if route.explicitAcceptRangesNone {
            extraHeaders.append("Accept-Ranges: none")
        } else if route.supportsRanges && !(request.method == "HEAD" && route.omitAcceptRangesOnHead) {
            extraHeaders.append("Accept-Ranges: bytes")
        }
        if let etag = route.etag {
            extraHeaders.append("ETag: \(etag)")
        }
        if let filename = route.contentDispositionFilename {
            extraHeaders.append("Content-Disposition: attachment; filename=\"\(filename)\"")
        }

        var contentLength = totalSize

        if route.supportsRanges, let rangeHeader = request.headers["range"] {
            switch parseByteRange(rangeHeader, totalSize: totalSize) {
            case .valid(let start, let end):
                statusLine = "HTTP/1.1 206 Partial Content"
                contentLength = end - start + 1
                extraHeaders.append("Content-Range: bytes \(start)-\(end)/\(totalSize)")
                if request.method != "HEAD" {
                    responseBody = route.data.subdata(in: start..<(end + 1))
                }
            case .invalid:
                let lines = [
                    "HTTP/1.1 416 Range Not Satisfiable",
                    "Content-Range: bytes */\(totalSize)",
                    "Content-Length: 0",
                    "Connection: close",
                    "",
                    ""
                ]
                return HTTPResponsePlan(
                    headerBytes: Data(lines.joined(separator: "\r\n").utf8),
                    body: Data(),
                    dropAfterBytes: nil,
                    chunkDelay: nil,
                    chunkSize: route.chunkSize
                )
            case .none:
                break
            }
        }

        var lines = [
            statusLine,
            "Content-Type: application/octet-stream",
            "Content-Length: \(contentLength)",
            "Connection: close"
        ]
        lines.append(contentsOf: extraHeaders)
        lines.append("")
        lines.append("")

        return HTTPResponsePlan(
            headerBytes: Data(lines.joined(separator: "\r\n").utf8),
            body: responseBody,
            dropAfterBytes: request.method == "HEAD" ? nil : route.dropAfterBytes,
            chunkDelay: request.method == "HEAD" ? nil : route.chunkDelay,
            chunkSize: route.chunkSize
        )
    }

    private func normalizedPath(_ raw: String) -> String {
        let stripped = raw.split(separator: "?", maxSplits: 1).first.map(String.init) ?? raw
        return stripped.hasPrefix("/") ? stripped : "/\(stripped)"
    }

    private func makeTextPlan(status: String, body: Data) -> HTTPResponsePlan {
        let header = [
            "HTTP/1.1 \(status)",
            "Content-Length: \(body.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        return HTTPResponsePlan(
            headerBytes: Data(header.utf8),
            body: body,
            dropAfterBytes: nil,
            chunkDelay: nil,
            chunkSize: 16_384
        )
    }

    private enum ParsedRange {
        case valid(Int, Int)
        case invalid
        case none
    }

    /// Parses `Range: bytes=start-end`, `bytes=start-`, or `bytes=-suffix` per RFC 9110.
    private func parseByteRange(_ header: String, totalSize: Int) -> ParsedRange {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes=") else { return .none }
        let spec = String(trimmed.dropFirst("bytes=".count))
        guard !spec.contains(",") else { return .invalid }
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, totalSize > 0 else { return .invalid }

        let startStr = String(parts[0])
        let endStr = String(parts[1])

        if startStr.isEmpty, let suffix = Int(endStr), suffix > 0 {
            let start = max(0, totalSize - suffix)
            return .valid(start, totalSize - 1)
        }

        guard let start = Int(startStr), start >= 0, start < totalSize else {
            return .invalid
        }

        if endStr.isEmpty {
            return .valid(start, totalSize - 1)
        }

        guard let rawEnd = Int(endStr), rawEnd >= start else {
            return .invalid
        }
        return .valid(start, min(rawEnd, totalSize - 1))
    }
}

/// Bridges a single `NWConnection` socket lifecycle without leaking non-Sendable types into `MockHTTPServer`.
private enum MockConnectionRunner {
    static func run(connection: NWConnection, queue: DispatchQueue, server: MockHTTPServer) {
        Task { await server.connectionStarted() }
        connection.start(queue: queue)
        receiveHeaders(connection: connection, buffer: Data(), queue: queue, server: server)
    }

    private static func receiveHeaders(
        connection: NWConnection,
        buffer: Data,
        queue: DispatchQueue,
        server: MockHTTPServer
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, isComplete, error in
            var accumulated = buffer
            if let data {
                accumulated.append(data)
            }

            if let separatorRange = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = accumulated.subdata(in: accumulated.startIndex..<separatorRange.lowerBound)
                guard let request = parseRequest(headerData) else {
                    connection.cancel()
                    return
                }
                Task {
                    let plan = await server.planResponse(for: request)
                    await write(plan: plan, on: connection, queue: queue)
                    await server.connectionFinished()
                }
                return
            }

            if isComplete || error != nil {
                connection.cancel()
                return
            }

            receiveHeaders(connection: connection, buffer: accumulated, queue: queue, server: server)
        }
    }

    private static func parseRequest(_ data: Data) -> HTTPRequestHead? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }

        return HTTPRequestHead(
            method: String(parts[0]).uppercased(),
            path: String(parts[1]),
            headers: headers
        )
    }

    private static func write(plan: HTTPResponsePlan, on connection: NWConnection, queue: DispatchQueue) async {
        do {
            try await sendData(plan.headerBytes, on: connection)

            let effectiveBody: Data
            let shouldDropAbruptly: Bool
            if let dropAfter = plan.dropAfterBytes, dropAfter < plan.body.count {
                effectiveBody = plan.body.prefix(max(0, dropAfter))
                shouldDropAbruptly = true
            } else {
                effectiveBody = plan.body
                shouldDropAbruptly = false
            }

            if !effectiveBody.isEmpty {
                var offset = 0
                while offset < effectiveBody.count {
                    let end = min(offset + plan.chunkSize, effectiveBody.count)
                    let chunk = effectiveBody.subdata(in: offset..<end)
                    try await sendData(chunk, on: connection)
                    offset = end
                    if let delay = plan.chunkDelay, offset < effectiveBody.count {
                        try await Task.sleep(for: delay)
                    }
                }
            }

            if shouldDropAbruptly {
                // Force an immediate TCP teardown so URLSession observes a mid-stream network error.
                connection.forceCancel()
            } else {
                connection.send(
                    content: nil,
                    contentContext: .defaultMessage,
                    isComplete: true,
                    completion: .contentProcessed { _ in
                        connection.cancel()
                    }
                )
            }
        } catch {
            connection.forceCancel()
        }
    }

    private static func sendData(_ data: Data, on connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }
}
