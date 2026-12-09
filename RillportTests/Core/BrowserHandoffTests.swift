import Foundation
import Testing
@testable import Rillport

struct BrowserHandoffTests {
    @Test
    func parsesRillportDownloadAndGrabURLs() throws {
        let downloadURL = URL(string: "rillport://download?url=https%3A%2F%2Fexample.com%2Ffile.zip&filename=custom.zip&referer=https%3A%2F%2Fexample.com%2Fpage")!
        let parsed = try #require(BrowserHandoffParser.parse(url: downloadURL))
        #expect(parsed.url.absoluteString == "https://example.com/file.zip")
        #expect(parsed.filename == "custom.zip")
        #expect(parsed.headers["Referer"] == "https://example.com/page")

        let grabPayload = BrowserHandoffPayload(
            url: URL(string: "https://cdn.example.com/video.m3u8")!,
            filename: "clip.m3u8",
            headers: ["Cookie": "sid=abc123", "Referer": "https://cdn.example.com"]
        )
        let jsonData = try JSONEncoder().encode(grabPayload)
        let b64url = jsonData.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let grabURL = URL(string: "rillport://grab?payload=\(b64url)")!
        let parsedGrab = try #require(BrowserHandoffParser.parse(url: grabURL))
        #expect(parsedGrab == grabPayload)

        let invalidScheme = URL(string: "https://example.com/file.zip")!
        #expect(BrowserHandoffParser.parse(url: invalidScheme) == nil)
    }

    @Test
    func localIPCServerHandlesHealthAndDownloadHandoff() async throws {
        let server = LocalIPCServer()
        try await server.start(port: 0)
        defer { Task { await server.stop() } }

        let port = await server.port
        #expect(port > 0)

        let stream = await server.payloadStream()
        let healthURL = URL(string: "http://127.0.0.1:\(port)/health")!
        let (healthData, healthResp) = try await URLSession.shared.data(from: healthURL)
        let httpHealth = try #require(healthResp as? HTTPURLResponse)
        #expect(httpHealth.statusCode == 200)
        #expect(String(decoding: healthData, as: UTF8.self).contains("Rillport"))

        let expectedPayload = BrowserHandoffPayload(
            url: URL(string: "https://example.com/archive.tar.gz")!,
            filename: "archive.tar.gz",
            headers: ["Cookie": "session=xyz", "Referer": "https://example.com/dl"]
        )
        var postReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/download")!)
        postReq.httpMethod = "POST"
        postReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        postReq.setValue("chrome-extension://test-extension-id", forHTTPHeaderField: "Origin")
        postReq.setValue("1", forHTTPHeaderField: "X-Rillport-Extension")
        postReq.httpBody = try JSONEncoder().encode(expectedPayload)

        let (_, postResp) = try await URLSession.shared.data(for: postReq)
        let httpPost = try #require(postResp as? HTTPURLResponse)
        #expect(httpPost.statusCode == 202)
        #expect(httpPost.value(forHTTPHeaderField: "Access-Control-Allow-Origin") == "chrome-extension://test-extension-id")

        var iterator = stream.makeAsyncIterator()
        let received = await iterator.next()
        #expect(received == expectedPayload)
    }

    @Test
    func localIPCServerRejectsUntrustedOriginsAndMissingHeader() async throws {
        let server = LocalIPCServer()
        try await server.start(port: 0)
        defer { Task { await server.stop() } }

        let port = await server.port
        let body = try JSONEncoder().encode(
            BrowserHandoffPayload(url: URL(string: "https://example.com/payload.zip")!)
        )

        var evilOriginReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/download")!)
        evilOriginReq.httpMethod = "POST"
        evilOriginReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        evilOriginReq.setValue("https://evil.example", forHTTPHeaderField: "Origin")
        evilOriginReq.setValue("1", forHTTPHeaderField: "X-Rillport-Extension")
        evilOriginReq.httpBody = body

        let (_, evilResp) = try await URLSession.shared.data(for: evilOriginReq)
        let httpEvil = try #require(evilResp as? HTTPURLResponse)
        #expect(httpEvil.statusCode == 403)
        #expect(httpEvil.value(forHTTPHeaderField: "Access-Control-Allow-Origin") == nil)

        var missingHeaderReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/download")!)
        missingHeaderReq.httpMethod = "POST"
        missingHeaderReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        missingHeaderReq.setValue("chrome-extension://test-extension-id", forHTTPHeaderField: "Origin")
        missingHeaderReq.httpBody = body

        let (_, missingResp) = try await URLSession.shared.data(for: missingHeaderReq)
        let httpMissing = try #require(missingResp as? HTTPURLResponse)
        #expect(httpMissing.statusCode == 403)
    }

    @Test
    func parsesRillportSchemeSanitizesTraversalFilenames() throws {
        let traversalURL = URL(string: "rillport://download?url=https%3A%2F%2Fexample.com%2Fa.zip&filename=..%2F..%2F.zshrc")!
        let parsed = try #require(BrowserHandoffParser.parse(url: traversalURL))
        #expect(parsed.filename == ".zshrc")
    }

    @Test
    func sanitizedForHistoryStripsSensitiveHeadersOnCompletion() {
        let item = DownloadItem(
            url: URL(string: "https://example.com/private.zip")!,
            destinationDirectory: URL(filePath: "/tmp"),
            filename: "private.zip",
            status: .completed,
            requestHeaders: [
                "Cookie": "secret=123",
                "Authorization": "Bearer token",
                "Referer": "https://example.com/"
            ]
        )

        let sanitized = item.sanitizedForHistory()
        #expect(sanitized.requestHeaders["Cookie"] == nil)
        #expect(sanitized.requestHeaders["Authorization"] == nil)
        #expect(sanitized.requestHeaders["Referer"] == "https://example.com/")
    }
}
