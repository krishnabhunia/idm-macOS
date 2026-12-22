import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import DownloadCore

/// Playlists, manifests, video headers and answers come from any web page, and the app looks at them without a click.
/// Swift ends the app when a number overflows, so none of these may do that.
@Suite(.timeLimit(.minutes(2))) struct HostileStreamTests {
    /// The files that `list` below names.
    private func site() -> FakeMediaSite {
        let site = FakeMediaSite()
        site.set("/v.m3u8", list())
        site.set("/0.ts", String(repeating: "x", count: 1000))
        site.set("/i.mp4", "x")
        return site
    }
    private func list(_ seconds: String = "10", before: String = "") -> String {
        "#EXTM3U\n\(before)#EXTINF:\(seconds),\n0.ts\n#EXTINF:10,\n1.ts\n#EXT-X-ENDLIST\n"
    }
    private func inspect(_ text: String, _ site: FakeMediaSite) async throws -> FoundMedia {
        site.set("/a", text)
        return try await MediaFetcher(site: site).inspect(site.url("/a"), title: "", page: nil, context: .init())
    }

    @Test(arguments: ["9223372036854775807", "-9223372036854775808", "0", "x"]) func aSillyBitRateIsIgnored(rate: String) async throws {
        let media = try await inspect("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=\(rate),RESOLUTION=640x360\nv.m3u8", site())
        #expect(media.variants.map(\.label) == ["360p TS"])
        #expect(media.variants.first?.bitrate == nil && media.variants.first?.size == nil)
    }

    @Test func theOtherBitRateIsUsedWhenOneIsSilly() async throws {
        let media = try await inspect("#EXTM3U\n#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=-1,BANDWIDTH=8000\nv.m3u8", site())
        #expect(media.variants.first?.size == 20_000)
    }

    @Test(arguments: ["inf", "nan", "-3", "1e300"]) func aSillyLengthCountsAsZero(seconds: String) async throws {
        let site = site()
        site.set("/v.m3u8", list(seconds))
        let master = try await inspect("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=8000,RESOLUTION=640x360\nv.m3u8", site)
        #expect(master.variants.first?.size == 10_000)
        #expect(try await inspect(list(seconds), site).variants.first?.label == "Video TS")
    }

    @Test func aTinyFirstPieceMakesNoHugeEstimate() async throws {
        let text = "#EXTM3U\n#EXTINF:1e-300,\n0.ts\n#EXTINF:99999999,\n1.ts\n#EXT-X-ENDLIST"
        #expect(try await inspect(text, site()).variants.first?.size == nil)
        // The same with the length given in the playlist.
        let ranged = text.replacingOccurrences(of: "\n0.ts", with: "\n#EXT-X-BYTERANGE:1000@0\n0.ts")
        #expect(try await inspect(ranged, site()).variants.first?.size == nil)
    }

    @Test func pieceNumbersMayReachTheEnd() async throws {
        let text = list(before: "#EXT-X-MEDIA-SEQUENCE:18446744073709551615\n")
        #expect(try await inspect(text, site()).variants.count == 1)
    }

    private func manifest(_ timeline: String, template: String = #"media="$Time$.m4s""#, bandwidth: String = "800000",
                          total: String = "PT10S") -> String {
        """
        <MPD mediaPresentationDuration="\(total)"><Period><AdaptationSet mimeType="video/mp4">
        <SegmentTemplate \(template)>\(timeline)</SegmentTemplate>
        <Representation id="v" bandwidth="\(bandwidth)" width="640" height="360"/></AdaptationSet></Period></MPD>
        """
    }

    @Test(arguments: [
        #"<S d="4" r="9223372036854775807"/>"#, #"<S d="4" r="-9223372036854775808"/>"#,
        #"<S t="-9223372036854775808" d="4"/>"#, #"<S t="9223372036854775807" d="4"/>"#,
        #"<S t="0" d="4" r="-1"/><S t="9223372036854775807" d="4"/>"#, #"<S t="0" d="4" r="-1"/><S t="-9223372036854775808" d="4"/>"#,
        #"<S d="9223372036854775807"/>"#,
    ]) func aSillyTimelineIsRefused(entries: String) async throws {
        let media = try await inspect(manifest("<SegmentTimeline>\(entries)</SegmentTimeline>"), site())
        #expect(media.problem == .unsupported)
    }

    @Test(arguments: ["9223372036854775807", "-1", "0"]) func aSillyBandwidthInAManifestIsIgnored(bandwidth: String) async throws {
        let text = manifest("", template: #"duration="5" media="$Number$.m4s""#, bandwidth: bandwidth)
        let media = try await inspect(text, site())
        #expect(media.variants.map(\.label) == ["360p MP4"])
        #expect(media.variants.first?.size == nil)
    }

    @Test func aSillyWidthInATemplateIsIgnored() throws {
        for width in ["-9223372036854775808", "9223372036854775807"] {
            _ = try DASHManifest.expand("$Number%0\(width)d$", id: "v", bitrate: nil, number: 7, time: 0)
        }
    }

    @Test func manyPeriodsCannotFillTheMemory() async throws {
        let period = #"<Period duration="PT101000S"><AdaptationSet mimeType="video/mp4"><SegmentTemplate duration="1" media="$Number$.m4s"/><Representation id="v"/></AdaptationSet></Period>"#
        let media = try await inspect("<MPD>\(String(repeating: period, count: 1000))</MPD>", site())
        #expect(media.problem == .unsupported)
    }

    @Test(arguments: [#"media="$Time$.m4s"><SegmentTimeline><S t="0" d="1"/></SegmentTimeline></SegmentTemplate>"#,
                      #"media="$Number$.m4s" duration="1"/>"#, #"media="$Number$.m4s"/>"#])
    func aLastPeriodThatEndsBeforeItStartsIsRefused(template: String) async throws {
        let video = #"<AdaptationSet mimeType="video/mp4"><SegmentTemplate timescale="4294967295" \#(template)<Representation id="v"/></AdaptationSet>"#
        let long = String(repeating: "<Period duration=\"PT99999999S\">\(video)</Period>", count: 30)
        let media = try await inspect("<MPD mediaPresentationDuration=\"PT10S\">\(long)<Period>\(video)</Period></MPD>", site())
        #expect(media.problem == .unsupported)
    }

    @Test func aSillyFileSizeIsIgnored() async throws {
        for size in ["9223372036854775807", "-5"] {
            let site = site()
            site.set("/clip.mp4", "x", type: "video/mp4")
            site.state.withLock { $0.ignoresRanges = true; $0.wrongLengths["/clip.mp4"] = size }
            let media = try await MediaFetcher(site: site).inspect(site.url("/clip.mp4"), title: "", page: nil, context: .init())
            #expect(media.variants.count == 1 && media.variants.first?.size == nil)
        }
    }

    /// The list of its parts would fill the memory.
    @Test func aFileOfSillySizeIsNotCutIntoParts() async throws {
        let site = site(), folder = try MediaTestFolder()
        site.set("/clip.mp4", "small", type: "video/mp4")
        site.state.withLock { $0.wrongLengths["/clip.mp4"] = "1099511627777" }
        let request = mediaRequest(.dash(manifest: site.url("/m.mpd"), videoID: "v", audioID: nil), container: "mp4", in: folder)
        site.set("/m.mpd", """
        <MPD mediaPresentationDuration="PT10S"><Period><AdaptationSet mimeType="video/mp4"><Representation id="v">
        <BaseURL>clip.mp4</BaseURL></Representation></AdaptationSet></Period></MPD>
        """)
        site.state.withLock { state in state.onRequest = { [unowned site] url in
            // After the first look, the server sends the whole file.
            if site.count(url.path) > 1 { site.state.withLock { $0.wrongLengths = [:] } }
        } }
        let events = MediaEvents()
        _ = try await MediaFetcher(site: site).run(request, onEvent: events.handler)
        #expect(events.plans.last?.videoPieces == 1)
    }

    // MARK: Random changes

    /// The same numbers in every run.
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    private static let numbers = [
        "0", "1", "-1", "-5", "7", "255", "4294967295", "4294967296", "1099511627775", "4398046511103", "1152921504606846975",
        "9223372036854775807", "-9223372036854775808", "9223372036854775808", "18446744073709551615", "0.001", "1e300", "-1e300", "inf", "nan", "",
    ]

    /// Replaces one to three numbers of a text.
    private func change(_ text: String, _ dice: inout Dice) -> String {
        var parts: [String] = []
        for character in text {
            let isDigit = character.isASCII && character.isNumber
            if let last = parts.last?.last, (last.isASCII && last.isNumber) == isDigit { parts[parts.count - 1].append(character) } else { parts.append(String(character)) }
        }
        let places = parts.indices.filter { parts[$0].first?.isNumber == true }
        for _ in 0..<Int.random(in: 1...3, using: &dice) {
            parts[places.randomElement(using: &dice)!] = Self.numbers.randomElement(using: &dice)!
        }
        return parts.joined()
    }

    private static let hlsMaster = """
    #EXTM3U
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",DEFAULT=YES,URI="v.m3u8"
    #EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=900000,BANDWIDTH=1000000,CODECS="avc1.4d401f",RESOLUTION=1280x720,AUDIO="a"
    v.m3u8
    #EXT-X-STREAM-INF:BANDWIDTH=64000,CODECS="mp4a.40.2"
    v.m3u8
    """
    private static let hlsMedia = """
    #EXTM3U
    #EXT-X-MEDIA-SEQUENCE:7
    #EXT-X-MAP:URI="i.mp4",BYTERANGE="700@0"
    #EXT-X-KEY:METHOD=AES-128,URI="key",IV=0x000102030405060708090A0B0C0D0E0F
    #EXTINF:4.5,
    #EXT-X-BYTERANGE:1000@700
    0.ts
    #EXT-X-KEY:METHOD=AES-128,URI="key"
    #EXTINF:4,
    #EXT-X-BYTERANGE:500
    0.ts
    #EXT-X-KEY:METHOD=NONE
    #EXTINF:4,
    0.ts
    #EXT-X-ENDLIST
    """
    private static let dashTimeline = """
    <MPD mediaPresentationDuration="PT0H0M10.5S"><Period start="PT0S" duration="PT5S"><AdaptationSet mimeType="video/mp4">
    <SegmentTemplate timescale="1000" presentationTimeOffset="0" startNumber="1" media="$Number%05d$-$Time$-$Bandwidth$" initialization="i.mp4">
    <SegmentTimeline><S t="0" d="1000" r="2"/><S d="500" r="-1"/><S t="4000" d="1000"/></SegmentTimeline></SegmentTemplate>
    <Representation id="1" bandwidth="800000" width="640" height="360"/></AdaptationSet>
    <AdaptationSet mimeType="audio/mp4"><SegmentTemplate timescale="1" duration="2" endNumber="3" media="$Number$"/><Representation id="2" bandwidth="64000"/></AdaptationSet>
    </Period></MPD>
    """
    private static let dashList = """
    <MPD mediaPresentationDuration="PT10S"><Period><AdaptationSet mimeType="video/mp4"><Representation id="1" bandwidth="800000" width="640" height="360">
    <SegmentList timescale="1" duration="5"><Initialization range="0-99"/><SegmentURL media="0.ts" mediaRange="100-199"/><SegmentURL media="0.ts" mediaRange="200-250"/></SegmentList>
    </Representation></AdaptationSet></Period></MPD>
    """

    @Test(arguments: 1...4 as ClosedRange<UInt64>) func randomNumbersInPlaylistsNeverEndTheApp(seed: UInt64) async throws {
        var dice = Dice(state: seed)
        let site = site()
        let events = MediaEvents()
        for _ in 0..<60 {
            for text in [Self.hlsMaster, Self.hlsMedia, Self.dashTimeline, Self.dashList] {
                let changed = change(text, &dice)
                if text == Self.hlsMedia { site.set("/v.m3u8", changed) }
                guard let media = try? await inspect(changed, site) else { continue }
                for variant in media.variants {
                    #expect(variant.size ?? 0 >= 0)
                    guard let tracks = try? await MediaReader(session: site, context: .init(), root: site.url("/a")).tracks(of: variant.source) else { continue }
                    let progress = MediaProgress(plan: MediaPlan(source: variant.source, container: "mp4"), tracks: tracks, onEvent: events.handler)
                    for (index, piece) in tracks[0].pieces.prefix(2).enumerated() {
                        await progress.finished(piece, tracks[0].kind, name: "\(index)", bytes: 1 << 40)
                    }
                    await progress.report()
                }
            }
        }
    }

    private static func box(_ type: String, _ body: [UInt8]) -> [UInt8] { bytes(UInt32(body.count + 8)) + Array(type.utf8) + body }
    private static func bytes(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) } }

    private static let header: [UInt8] = {
        let picture = [UInt8](repeating: 0, count: 24) + [2, 128, 1, 104] + [UInt8](repeating: 0, count: 50) + box("avcC", [1, 2, 3])
        let tables = box("stbl", box("stsd", bytes(0) + bytes(1) + box("avc1", picture)))
        let media = box("mdhd", bytes(0) + bytes(0) + bytes(0) + bytes(1000) + bytes(0)) + box("hdlr", bytes(0) + bytes(0) + Array("vide".utf8))
        return box("ftyp", bytes(0)) + box("moov", box("trak", box("tkhd", bytes(0) + bytes(0) + bytes(0) + bytes(1) + bytes(0)) + box("mdia", media + box("minf", tables))))
    }()
    private static let fragment = box("sidx", bytes(0) + bytes(0))
        + box("moof", box("traf", box("tfhd", bytes(0) + bytes(1)) + box("tfdt", bytes(1 << 24) + bytes(0) + bytes(5000)))) + box("mdat", [1, 2, 3])

    @Test func theSampleOfAVideoIsRead() throws {
        let tracks = FragmentedMP4.tracks(in: Data(Self.header))
        #expect(tracks[1]?.width == 640 && tracks[1]?.height == 360 && tracks[1]?.timescale == 1000)
        #expect(tracks[1]?.configuration == Data([1, 2, 3]))
        var piece = Data(Self.fragment)
        #expect(FragmentedMP4.firstTime(in: piece, tracks: tracks) == 5)
        try FragmentedMP4.move(&piece, by: 2.5, tracks: tracks)
        #expect(FragmentedMP4.firstTime(in: piece, tracks: tracks) == 7.5)
    }

    @Test(arguments: 1...4 as ClosedRange<UInt64>) func randomBytesInVideoBoxesNeverEndTheApp(seed: UInt64) {
        var dice = Dice(state: seed)
        func changed(_ bytes: [UInt8]) -> Data {
            var bytes = bytes
            for _ in 0..<Int.random(in: 1...6, using: &dice) {
                let value: UInt8 = [0, 1, 0x7F, 0x80, 0xFF, UInt8.random(in: 0...255, using: &dice)].randomElement(using: &dice)!
                let start = bytes.indices.randomElement(using: &dice)!
                for index in start..<min(start + [1, 4, 8].randomElement(using: &dice)!, bytes.count) { bytes[index] = value }
            }
            return Data(bytes.prefix(Bool.random(using: &dice) ? bytes.count : Int.random(in: 0...bytes.count, using: &dice)))
        }
        let good = FragmentedMP4.tracks(in: Data(Self.header))
        for _ in 0..<3000 {
            let tracks = FragmentedMP4.tracks(in: changed(Self.header))
            // A part of a longer piece of memory does not begin at 0.
            var piece = (Data([0]) + changed(Self.fragment)).dropFirst()
            _ = FragmentedMP4.firstTime(in: piece, tracks: tracks)
            let shift = [0.5, -1e9, 1e18, .infinity, .nan].randomElement(using: &dice)!
            try? FragmentedMP4.move(&piece, by: shift, tracks: good)
        }
    }

    @Test(arguments: 1...4 as ClosedRange<UInt64>) func randomNumbersInHeadersNeverEndTheApp(seed: UInt64) throws {
        var dice = Dice(state: seed)
        let url = URL(string: "https://media.example.org/a.mp4")!
        for _ in 0..<500 {
            let headers = ["Content-Length": change("100", &dice), "Content-Range": change("bytes 0-99/1234", &dice)]
            let status = [200, 206, 416].randomElement(using: &dice)!
            let reply = HTTPReply(try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)), asked: url)
            let media = MediaReply(url: url, status: status, headers: headers)
            for size in [reply.length, reply.range?.total, reply.probe.totalBytes, media.length, media.range?.total, media.range?.first].compactMap({ $0 }) {
                #expect((0..<1 << 50).contains(size), "\(headers)")
            }
        }
    }
}
