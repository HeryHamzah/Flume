import Foundation
import Testing
@testable import Rillport

struct HLSPlaylistParserTests {
    @Test
    func parsesMasterPlaylistAndSortsByBandwidth() throws {
        let m3u8 = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=1200000,RESOLUTION=1280x720,CODECS="avc1.4d401f,mp4a.40.2",FRAME-RATE=30.0
        low/index.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=4500000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2",FRAME-RATE=60.0
        https://cdn.example.com/high/index.m3u8
        """
        let baseURL = URL(string: "https://example.com/video/master.m3u8")!
        let parsed = try HLSPlaylistParser.parse(m3u8, baseURL: baseURL)

        guard case .master(let variants) = parsed else {
            Issue.record("Expected master playlist")
            return
        }
        #expect(variants.count == 2)
        #expect(variants[0].bandwidth == 4_500_000)
        #expect(variants[0].resolution == "1920x1080")
        #expect(variants[0].url.absoluteString == "https://cdn.example.com/high/index.m3u8")
        #expect(variants[1].bandwidth == 1_200_000)
        #expect(variants[1].url.absoluteString == "https://example.com/video/low/index.m3u8")
    }

    @Test
    func parsesMediaPlaylistWithInitMapAndByteRange() throws {
        let m3u8 = """
        #EXTM3U
        #EXT-X-TARGETDURATION:6
        #EXT-X-MAP:URI="init.mp4",BYTERANGE="512@0"
        #EXTINF:5.5,
        #EXT-X-BYTERANGE:1024@512
        media.m4s
        #EXTINF:4.0,
        #EXT-X-BYTERANGE:2048
        media.m4s
        #EXT-X-ENDLIST
        """
        let baseURL = URL(string: "https://example.com/hls/stream.m3u8")!
        let parsed = try HLSPlaylistParser.parse(m3u8, baseURL: baseURL)

        guard case .media(let segments, let targetDuration, let isEndList) = parsed else {
            Issue.record("Expected media playlist")
            return
        }
        #expect(targetDuration == 6)
        #expect(isEndList == true)
        #expect(segments.count == 2)
        #expect(segments[0].initSegmentURL?.absoluteString == "https://example.com/hls/init.mp4")
        #expect(segments[0].initByteRange == 0..<512)
        #expect(segments[0].byteRange == 512..<1536)
        #expect(segments[1].byteRange == 1536..<3584)
    }

    @Test
    func rejectsMissingEXTM3UHeader() {
        let baseURL = URL(string: "https://example.com/bad.m3u8")!
        #expect(throws: HLSParserError.invalidHeader) {
            try HLSPlaylistParser.parse("not a playlist", baseURL: baseURL)
        }
    }
}
