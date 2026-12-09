import CryptoKit
import Foundation
import Testing

@Suite("MockHTTPServer Harness")
struct MockHTTPServerTests {
    @Test("Serves deterministic seeded payload with 200 OK and matching SHA-256")
    func servesDeterministicPayload() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let payload = MockPayload.deterministic(size: 64 * 1024, seed: 42)
        let expectedHash = MockPayload.sha256Hex(of: payload)
        await server.register(
            path: "/asset.bin",
            route: MockRoute(data: payload, etag: "\"v1\"", supportsRanges: true)
        )

        let url = baseURL.appending(path: "asset.bin")
        let (data, response) = try await URLSession.shared.data(from: url)
        let http = try #require(response as? HTTPURLResponse)

        #expect(http.statusCode == 200)
        #expect(http.value(forHTTPHeaderField: "ETag") == "\"v1\"")
        #expect(http.value(forHTTPHeaderField: "Accept-Ranges") == "bytes")
        #expect(data.count == payload.count)
        #expect(MockPayload.sha256Hex(of: data) == expectedHash)
    }

    @Test("Supports 206 Partial Content Range requests with Content-Range header")
    func supportsRangeRequests() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let payload = MockPayload.deterministic(size: 32 * 1024, seed: 7)
        await server.register(path: "/range.bin", route: MockRoute(data: payload, supportsRanges: true))

        var request = URLRequest(url: baseURL.appending(path: "range.bin"))
        request.setValue("bytes=1024-4095", forHTTPHeaderField: "Range")

        let (data, response) = try await URLSession.shared.data(for: request)
        let http = try #require(response as? HTTPURLResponse)

        #expect(http.statusCode == 206)
        #expect(http.value(forHTTPHeaderField: "Content-Range") == "bytes 1024-4095/\(payload.count)")
        #expect(data == payload.subdata(in: 1024..<4096))
    }

    @Test("Falls back to 200 OK without Accept-Ranges when range support is disabled")
    func nonRangeFallback() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let payload = MockPayload.deterministic(size: 8192, seed: 99)
        await server.register(path: "/legacy.bin", route: MockRoute(data: payload, supportsRanges: false))

        var request = URLRequest(url: baseURL.appending(path: "legacy.bin"))
        request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")

        let (data, response) = try await URLSession.shared.data(for: request)
        let http = try #require(response as? HTTPURLResponse)

        #expect(http.statusCode == 200)
        #expect(http.value(forHTTPHeaderField: "Accept-Ranges") == nil)
        #expect(data == payload)
    }

    @Test("Resolves 302 redirect and exposes Content-Disposition filename on HEAD")
    func redirectAndContentDisposition() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let payload = MockPayload.deterministic(size: 4096, seed: 11)
        await server.register(path: "/download", route: MockRoute(redirectLocation: "/files/archive.zip"))
        await server.register(
            path: "/files/archive.zip",
            route: MockRoute(data: payload, etag: "\"zip-1\"", contentDispositionFilename: "Rillport-1.0.zip")
        )

        var headRequest = URLRequest(url: baseURL.appending(path: "download"))
        headRequest.httpMethod = "HEAD"

        let (data, response) = try await URLSession.shared.data(for: headRequest)
        let http = try #require(response as? HTTPURLResponse)

        #expect(data.isEmpty)
        #expect(http.statusCode == 200)
        #expect(http.url?.path == "/files/archive.zip")
        #expect(http.value(forHTTPHeaderField: "Content-Disposition") == "attachment; filename=\"Rillport-1.0.zip\"")
        #expect(http.value(forHTTPHeaderField: "Content-Length") == "\(payload.count)")
    }

    @Test("Simulates mid-stream drop, ETag mutation, and throttled chunk delivery")
    func faultsAndThrottling() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let payload = MockPayload.deterministic(size: 32 * 1024, seed: 123)
        let url = baseURL.appending(path: "faulty.bin")

        await server.register(
            path: "/faulty.bin",
            route: MockRoute(
                data: payload,
                etag: "\"etag-a\"",
                dropAfterBytes: 4096,
                chunkSize: 2048
            )
        )

        // 1. Mid-stream drop must fail the transfer instead of returning truncated 200 data.
        var didThrow = false
        do {
            _ = try await URLSession.shared.data(from: url)
        } catch {
            didThrow = true
        }
        #expect(didThrow)

        // 2. ETag mutation must be observable on subsequent requests.
        await server.updateETag(path: "/faulty.bin", etag: "\"etag-b\"")
        await server.updateDropAfterBytes(path: "/faulty.bin", dropAfterBytes: nil)

        var head = URLRequest(url: url)
        head.httpMethod = "HEAD"
        let (_, headResp) = try await URLSession.shared.data(for: head)
        let headHTTP = try #require(headResp as? HTTPURLResponse)
        #expect(headHTTP.value(forHTTPHeaderField: "ETag") == "\"etag-b\"")

        // 3. Throttled delivery across multiple chunks must take at least the injected delay and match SHA-256.
        await server.register(
            path: "/slow.bin",
            route: MockRoute(
                data: payload,
                chunkDelay: .milliseconds(30),
                chunkSize: 8192
            )
        )
        let clock = ContinuousClock()
        let start = clock.now
        let (slowData, slowResp) = try await URLSession.shared.data(from: baseURL.appending(path: "slow.bin"))
        let elapsed = start.duration(to: clock.now)
        let slowHTTP = try #require(slowResp as? HTTPURLResponse)

        #expect(slowHTTP.statusCode == 200)
        #expect(elapsed >= .milliseconds(80))
        #expect(MockPayload.sha256Hex(of: slowData) == MockPayload.sha256Hex(of: payload))
    }
}
