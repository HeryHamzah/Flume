import Foundation
import Testing
@testable import Rillport

@Suite("Domain Models & Atomic ResumeStore")
struct ResumeStoreTests {
    @Test("DownloadCategory infers categories from file extensions")
    func categoryInference() {
        #expect(DownloadCategory.infer(fromFilename: "release.zip") == .archives)
        #expect(DownloadCategory.infer(fromFilename: "ubuntu.dmg") == .diskImages)
        #expect(DownloadCategory.infer(fromFilename: "report.pdf") == .documents)
        #expect(DownloadCategory.infer(fromFilename: "clip.mp4") == .media)
        #expect(DownloadCategory.infer(fromFilename: "binary.bin") == .other)
    }

    @Test("Atomic manifest write and read round-trips cleanly")
    func manifestRoundTrip() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "rillport-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = ResumeStore(stagingRoot: tempRoot)
        let downloadID = UUID()
        let manifest = ResumeManifest(
            downloadID: downloadID,
            sourceURL: URL(string: "https://example.com/archive.zip")!,
            filename: "archive.zip",
            totalBytes: 1024,
            etag: "\"v1\"",
            lastModified: "Wed, 21 Oct 2015 07:28:00 GMT",
            supportsRanges: true,
            segments: [
                SegmentState(id: 0, startOffset: 0, endOffset: 511, downloadedBytes: 512, isCompleted: true),
                SegmentState(id: 1, startOffset: 512, endOffset: 1023, downloadedBytes: 256, isCompleted: false)
            ],
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        try await store.saveManifest(manifest)
        let loaded = try await store.loadManifest(for: downloadID)
        #expect(loaded == manifest)

        // Overwrite existing manifest atomically (exercises replaceItemAt path).
        var updated = manifest
        updated.segments[1].downloadedBytes = 512
        updated.segments[1].isCompleted = true
        try await store.saveManifest(updated)
        let reloaded = try await store.loadManifest(for: downloadID)
        #expect(reloaded == updated)

        // Ensure no leftover .tmp file remains after atomic replacement.
        let stagingDir = await store.stagingDirectory(for: downloadID)
        let contents = try FileManager.default.contentsOfDirectory(atPath: stagingDir.path)
        #expect(contents.contains("manifest.json"))
        #expect(!contents.contains("manifest.json.tmp"))
    }

    @Test("Throws typed errors on missing or corrupted manifest")
    func missingAndCorruptedManifest() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "rillport-err-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = ResumeStore(stagingRoot: tempRoot)
        let missingID = UUID()

        await #expect(throws: ResumeStoreError.manifestNotFound(missingID)) {
            _ = try await store.loadManifest(for: missingID)
        }

        let dir = await store.stagingDirectory(for: missingID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{ invalid json".utf8).write(to: await store.manifestURL(for: missingID))

        await #expect(throws: ResumeStoreError.corruptedManifest(missingID)) {
            _ = try await store.loadManifest(for: missingID)
        }
    }

    @Test("Collision-safe filename resolution increments suffix without overwriting existing files")
    func collisionSafeFilenameResolution() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "rillport-dest-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ResumeStore(stagingRoot: tempDir)

        let first = await store.resolveUniqueDestination(in: tempDir, filename: "installer.dmg")
        #expect(first.lastPathComponent == "installer.dmg")

        try Data("a".utf8).write(to: first)
        let second = await store.resolveUniqueDestination(in: tempDir, filename: "installer.dmg")
        #expect(second.lastPathComponent == "installer (1).dmg")

        try Data("b".utf8).write(to: second)
        let third = await store.resolveUniqueDestination(in: tempDir, filename: "installer.dmg")
        #expect(third.lastPathComponent == "installer (2).dmg")

        // Extensionless file
        let noExt = tempDir.appending(path: "README")
        try Data("readme".utf8).write(to: noExt)
        let nextNoExt = await store.resolveUniqueDestination(in: tempDir, filename: "README")
        #expect(nextNoExt.lastPathComponent == "README (1)")
    }

    @Test("Path traversal filenames are sanitized within destination directory")
    func pathTraversalFilenameIsSanitized() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "rillport-traversal-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ResumeStore(stagingRoot: tempDir)
        let cases = [
            "../../.zshrc",
            "../../../Library/LaunchAgents/evil.plist",
            "..\\evil.sh",
            "sub/dir/file.zip",
            ".",
            "..",
            ""
        ]

        for rawName in cases {
            let resolved = await store.resolveUniqueDestination(in: tempDir, filename: rawName)
            #expect(resolved.deletingLastPathComponent().standardizedFileURL == tempDir.standardizedFileURL)
            #expect(!resolved.lastPathComponent.contains("/"))
            #expect(resolved.lastPathComponent != "..")
            #expect(resolved.lastPathComponent != ".")
        }
    }
}
