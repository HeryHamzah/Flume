import Foundation
import OSLog

/// Plans contiguous byte-range segments for multi-connection downloads.
nonisolated enum SegmentPlanner {
    static func makeSegments(
        totalBytes: Int64?,
        supportsRanges: Bool,
        maxConnections: Int,
        minimumSegmentSize: Int64 = 256 * 1024
    ) -> [SegmentState] {
        guard supportsRanges, let totalBytes, totalBytes > 0 else {
            let endOffset = max(0, (totalBytes ?? 0) - 1)
            return [SegmentState(id: 0, startOffset: 0, endOffset: endOffset, downloadedBytes: 0, isCompleted: false)]
        }

        let safeMax = max(1, maxConnections)
        let minSize = max(1, minimumSegmentSize)
        let possibleSegments = Int(max(1, totalBytes / minSize))
        let count = min(safeMax, possibleSegments)

        let baseSize = totalBytes / Int64(count)
        let remainder = totalBytes % Int64(count)

        var segments: [SegmentState] = []
        segments.reserveCapacity(count)

        var cursor: Int64 = 0
        for index in 0..<count {
            let extra: Int64 = Int64(index) < remainder ? 1 : 0
            let length = baseSize + extra
            let end = cursor + length - 1
            segments.append(
                SegmentState(
                    id: index,
                    startOffset: cursor,
                    endOffset: end,
                    downloadedBytes: 0,
                    isCompleted: false
                )
            )
            cursor = end + 1
        }
        return segments
    }
}

nonisolated enum SegmentWorkerError: Error, LocalizedError, Sendable, Equatable {
    case unexpectedStatusCode(Int)
    case missingRangeSupport

    var errorDescription: String? {
        switch self {
        case .unexpectedStatusCode(let code):
            let reason = HTTPURLResponse.localizedString(forStatusCode: code)
            return "Server returned HTTP \(code) (\(reason))."
        case .missingRangeSupport:
            return "The server no longer supports byte-range (206) resume."
        }
    }
}

/// Streams a single byte-range (or full-stream fallback) into its staging `.part` file.
nonisolated enum SegmentWorker {
    private static let writeBufferSize = 32 * 1024

    static func download(
        segment: SegmentState,
        from url: URL,
        to fileURL: URL,
        headers: [String: String] = [:],
        supportsRanges: Bool,
        hasKnownLength: Bool,
        session: URLSession,
        limiters: [SpeedLimiter] = [],
        onProgress: @Sendable (Int64) async -> Void
    ) async throws {
        let useRangedTransfer = supportsRanges && hasKnownLength
        if useRangedTransfer && segment.isCompleted {
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        for (key, value) in headers where key.lowercased() != "range" {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let resumeOffset: Int64
        if useRangedTransfer {
            resumeOffset = segment.startOffset + segment.downloadedBytes
            if resumeOffset > segment.endOffset {
                return
            }
            request.setValue("bytes=\(resumeOffset)-\(segment.endOffset)", forHTTPHeaderField: "Range")
        } else {
            resumeOffset = 0
        }

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HTTPProbeError.invalidResponse
        }

        if useRangedTransfer {
            guard http.statusCode == 206 else {
                if http.statusCode == 200 {
                    throw SegmentWorkerError.missingRangeSupport
                }
                throw SegmentWorkerError.unexpectedStatusCode(http.statusCode)
            }
        } else {
            guard (200...299).contains(http.statusCode) else {
                throw SegmentWorkerError.unexpectedStatusCode(http.statusCode)
            }
        }

        let initialFileOffset: Int64 = supportsRanges ? segment.downloadedBytes : 0
        let handle = try prepareFileHandle(at: fileURL, offset: initialFileOffset)
        defer { try? handle.close() }

        var buffer: [UInt8] = []
        buffer.reserveCapacity(writeBufferSize)

        var totalWrittenForSegment = initialFileOffset
        let expectedSegmentBytes = hasKnownLength ? segment.totalBytes : Int64.max

        for try await byte in bytes {
            try Task.checkCancellation()
            buffer.append(byte)

            if buffer.count >= writeBufferSize {
                let flushed = try flushBuffer(&buffer, to: handle, maxRemaining: expectedSegmentBytes - totalWrittenForSegment)
                if flushed > 0 {
                    totalWrittenForSegment += flushed
                    for limiter in limiters {
                        try await limiter.consume(flushed)
                    }
                    await onProgress(flushed)
                }
            }
        }

        if !buffer.isEmpty {
            let flushed = try flushBuffer(&buffer, to: handle, maxRemaining: expectedSegmentBytes - totalWrittenForSegment)
            if flushed > 0 {
                totalWrittenForSegment += flushed
                for limiter in limiters {
                    try await limiter.consume(flushed)
                }
                await onProgress(flushed)
            }
        }

        try handle.synchronize()
    }

    private static func prepareFileHandle(at url: URL, offset: Int64) throws -> FileHandle {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
        }
        let handle = try FileHandle(forUpdating: url)
        // Truncate any uncommitted tail beyond the last persisted byte offset to guarantee no duplicate bytes.
        try handle.truncate(atOffset: UInt64(max(0, offset)))
        try handle.seek(toOffset: UInt64(max(0, offset)))
        return handle
    }

    private static func flushBuffer(
        _ buffer: inout [UInt8],
        to handle: FileHandle,
        maxRemaining: Int64
    ) throws -> Int64 {
        guard maxRemaining > 0, !buffer.isEmpty else {
            buffer.removeAll(keepingCapacity: true)
            return 0
        }
        let countToWrite = min(Int64(buffer.count), maxRemaining)
        let slice = Data(buffer.prefix(Int(countToWrite)))
        try handle.write(contentsOf: slice)
        buffer.removeAll(keepingCapacity: true)
        return countToWrite
    }
}
