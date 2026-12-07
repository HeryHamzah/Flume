import Foundation

/// A single quality/bitrate variant advertised by an HLS master playlist (`#EXT-X-STREAM-INF`).
nonisolated struct HLSVariant: Sendable, Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let bandwidth: Int
    let resolution: String?
    let codecs: String?
    let frameRate: Double?

    var displayLabel: String {
        var parts: [String] = []
        if let resolution {
            parts.append(resolution)
        }
        if bandwidth > 0 {
            let mbps = Double(bandwidth) / 1_000_000.0
            if mbps >= 1.0 {
                parts.append(String(format: "%.1f Mbps", mbps))
            } else {
                parts.append("\(bandwidth / 1000) kbps")
            }
        }
        if let frameRate {
            parts.append(String(format: "%.0f fps", frameRate))
        }
        return parts.isEmpty ? url.lastPathComponent : parts.joined(separator: " • ")
    }
}

/// A single downloadable media segment inside an HLS media playlist.
nonisolated struct HLSMediaSegment: Sendable, Equatable {
    let index: Int
    let url: URL
    let duration: Double
    let byteRange: Range<Int64>?
    let initSegmentURL: URL?
    let initByteRange: Range<Int64>?
}

/// Parsed representation of an `.m3u8` HLS playlist.
nonisolated enum HLSPlaylist: Sendable, Equatable {
    case master([HLSVariant])
    case media(segments: [HLSMediaSegment], targetDuration: Double, isEndList: Bool)
}

nonisolated enum HLSParserError: Error, LocalizedError, Sendable, Equatable {
    case invalidHeader
    case emptyPlaylist
    case invalidURI(String)

    var errorDescription: String? {
        switch self {
        case .invalidHeader:
            return "Invalid HLS playlist: missing #EXTM3U header."
        case .emptyPlaylist:
            return "HLS playlist contains no playable variants or segments."
        case .invalidURI(let raw):
            return "Invalid URI in HLS playlist: \(raw)"
        }
    }
}

/// Pure-Swift parser for HLS (`.m3u8`) master and media playlists.
///
/// Supports `#EXT-X-STREAM-INF`, `#EXTINF`, `#EXT-X-MAP` (fMP4 init segments),
/// `#EXT-X-BYTERANGE`, and `#EXT-X-ENDLIST` without requiring external tools.
nonisolated enum HLSPlaylistParser {
    static func parse(_ content: String, baseURL: URL) throws -> HLSPlaylist {
        let lines = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        guard lines.first?.hasPrefix("#EXTM3U") == true else {
            throw HLSParserError.invalidHeader
        }

        if lines.contains(where: { $0.hasPrefix("#EXT-X-STREAM-INF:") }) {
            return try parseMaster(lines: lines, baseURL: baseURL)
        }
        return try parseMedia(lines: lines, baseURL: baseURL)
    }

    private static func parseMaster(lines: [String], baseURL: URL) throws -> HLSPlaylist {
        var variants: [HLSVariant] = []
        var pendingAttributes: [String: String]?

        for line in lines {
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                let raw = String(line.dropFirst("#EXT-X-STREAM-INF:".count))
                pendingAttributes = parseAttributeList(raw)
            } else if !line.hasPrefix("#"), let attrs = pendingAttributes {
                guard let resolved = URL(string: line, relativeTo: baseURL)?.absoluteURL else {
                    throw HLSParserError.invalidURI(line)
                }
                let bandwidth = attrs["BANDWIDTH"].flatMap(Int.init) ?? 0
                let resolution = attrs["RESOLUTION"]
                let codecs = attrs["CODECS"]
                let frameRate = attrs["FRAME-RATE"].flatMap(Double.init)
                variants.append(
                    HLSVariant(
                        url: resolved,
                        bandwidth: bandwidth,
                        resolution: resolution,
                        codecs: codecs,
                        frameRate: frameRate
                    )
                )
                pendingAttributes = nil
            }
        }

        guard !variants.isEmpty else {
            throw HLSParserError.emptyPlaylist
        }
        return .master(variants.sorted { $0.bandwidth > $1.bandwidth })
    }

    private static func parseMedia(lines: [String], baseURL: URL) throws -> HLSPlaylist {
        var segments: [HLSMediaSegment] = []
        var targetDuration: Double = 0
        var isEndList = false
        var pendingDuration: Double?
        var pendingByteRange: Range<Int64>?
        var lastByteRangeEnd: Int64 = 0
        var currentInitURL: URL?
        var currentInitByteRange: Range<Int64>?

        for line in lines {
            if line.hasPrefix("#EXT-X-TARGETDURATION:") {
                let raw = String(line.dropFirst("#EXT-X-TARGETDURATION:".count))
                targetDuration = Double(raw) ?? 0
            } else if line == "#EXT-X-ENDLIST" {
                isEndList = true
            } else if line.hasPrefix("#EXT-X-MAP:") {
                let attrs = parseAttributeList(String(line.dropFirst("#EXT-X-MAP:".count)))
                if let uri = attrs["URI"], let resolved = URL(string: uri, relativeTo: baseURL)?.absoluteURL {
                    currentInitURL = resolved
                }
                if let rawRange = attrs["BYTERANGE"] {
                    currentInitByteRange = parseByteRange(rawRange, previousEnd: 0)
                } else {
                    currentInitByteRange = nil
                }
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                let raw = String(line.dropFirst("#EXT-X-BYTERANGE:".count))
                if let parsed = parseByteRange(raw, previousEnd: lastByteRangeEnd) {
                    pendingByteRange = parsed
                    lastByteRangeEnd = parsed.upperBound
                }
            } else if line.hasPrefix("#EXTINF:") {
                let raw = String(line.dropFirst("#EXTINF:".count))
                let durationStr = raw.split(separator: ",", maxSplits: 1).first.map(String.init) ?? raw
                pendingDuration = Double(durationStr.trimmingCharacters(in: .whitespaces)) ?? 0
            } else if !line.hasPrefix("#") {
                guard let resolved = URL(string: line, relativeTo: baseURL)?.absoluteURL else {
                    throw HLSParserError.invalidURI(line)
                }
                let index = segments.count
                segments.append(
                    HLSMediaSegment(
                        index: index,
                        url: resolved,
                        duration: pendingDuration ?? 0,
                        byteRange: pendingByteRange,
                        initSegmentURL: currentInitURL,
                        initByteRange: currentInitByteRange
                    )
                )
                pendingDuration = nil
                pendingByteRange = nil
            }
        }

        guard !segments.isEmpty else {
            throw HLSParserError.emptyPlaylist
        }
        return .media(segments: segments, targetDuration: targetDuration, isEndList: isEndList)
    }

    /// Parses `#EXT-X-BYTERANGE:<length>[@<offset>]` into a half-open `Range<Int64>`.
    private static func parseByteRange(_ raw: String, previousEnd: Int64) -> Range<Int64>? {
        let parts = raw.split(separator: "@", maxSplits: 1)
        guard let length = Int64(parts[0]), length > 0 else { return nil }
        let start = parts.count > 1 ? (Int64(parts[1]) ?? previousEnd) : previousEnd
        return start..<(start + length)
    }

    /// Splits RFC 8216 attribute lists while respecting quoted strings containing commas.
    private static func parseAttributeList(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        var current = ""
        var inQuotes = false

        func flush(_ entry: String) {
            let trimmed = entry.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { return }
            let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            var value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            result[key] = value
        }

        for char in raw {
            if char == "\"" {
                inQuotes.toggle()
                current.append(char)
            } else if char == "," && !inQuotes {
                flush(current)
                current = ""
            } else {
                current.append(char)
            }
        }
        if !current.isEmpty {
            flush(current)
        }
        return result
    }
}
