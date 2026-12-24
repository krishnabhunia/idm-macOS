import Foundation
import Synchronization
import Testing
@testable import DownloadCore

@Suite struct MediaInspectTests {
    private let master = """
    #EXTM3U
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Main",DEFAULT=YES,URI="audio.m3u8"
    #EXT-X-STREAM-INF:BANDWIDTH=1000000,CODECS="avc1.4d401f,mp4a.40.2",RESOLUTION=1280x720,AUDIO="a"
    720.m3u8
    #EXT-X-STREAM-INF:BANDWIDTH=9000000,CODECS="hvc1.2.4.L120,mp4a.40.2",RESOLUTION=1920x1080,AUDIO="a"
    1080-hevc.m3u8
    #EXT-X-STREAM-INF:BANDWIDTH=4000000,CODECS="avc1.640028,mp4a.40.2",RESOLUTION=1920x1080,AUDIO="a"
    1080.m3u8
    """
    private func list(_ piece: String, map: String? = nil, end: Bool = true, before: String = "") -> String {
        "#EXTM3U\n\(before)" + (map.map { "#EXT-X-MAP:URI=\"\($0)\"\n" } ?? "")
            + (0..<4).map { "#EXTINF:10,\n\($0)\(piece)\n" }.joined() + (end ? "#EXT-X-ENDLIST\n" : "")
    }
    private func inspect(_ site: FakeMediaSite, _ path: String, joiners: [any MediaJoining] = [],
                         context: RequestContext = .init()) async throws -> FoundMedia {
        try await MediaFetcher(site: site, joiners: joiners)
            .inspect(site.url(path), title: "Lecture 8", page: URL(string: "https://example.org/8"), context: context)
    }

    @Test func listsQualitiesBestFirst() async throws {
        let site = FakeMediaSite()
        site.set("/m.m3u8", master)
        for name in ["720", "1080", "1080-hevc"] { site.set("/\(name).m3u8", list(".m4s", map: "i.mp4")) }
        site.set("/audio.m3u8", list(".m4a", map: "ia.mp4"))
        site.set("/0.m4a", String(repeating: "x", count: 1000))
        let media = try await inspect(site, "/m.m3u8")

        #expect(media.problem == nil && !media.isAudio)
        #expect(media.title == "Lecture 8" && media.page?.path == "/8")
        #expect(media.variants.map(\.label) == ["1080p MP4", "720p MP4", "Audio M4A"])
        #expect(media.variants.map(\.container) == ["mp4", "mp4", "m4a"])
        // Bit rate times 40 seconds; for the sound, the size of the first piece times four.
        #expect(media.variants.map(\.size) == [20_000_000, 5_000_000, 4000])
        #expect(media.variants.map(\.sizeIsEstimate) == [true, true, true])
        #expect(media.variants[0].source == .hls(video: site.url("/1080.m3u8"), audio: site.url("/audio.m3u8")))
        #expect(media.variants[2].source == .hls(video: nil, audio: site.url("/audio.m3u8")))
        #expect(Set(media.variants.map(\.id)).count == 3)
    }

    @Test func transportStreamsAreMP4OnlyWhenSomebodyCanMakeOne() async throws {
        let site = FakeMediaSite()
        site.set("/m.m3u8", "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=8000,RESOLUTION=1920x1080\nv.m3u8")
        site.set("/v.m3u8", list(".ts"))
        #expect(try await inspect(site, "/m.m3u8").variants.map(\.label) == ["1080p TS"])
        #expect(try await inspect(site, "/m.m3u8", joiners: [FakeJoiner(["mp4"])]).variants.map(\.container) == ["ts"])
        let media = try await inspect(site, "/m.m3u8", joiners: [FakeJoiner(["mp4"]), FakeJoiner(["ts"])])
        #expect(media.variants.map(\.label) == ["1080p MP4"])
        #expect(media.variants.map(\.container) == ["mp4"])
    }

    /// Players load all of them, and the browser extension reports what they load.
    @Test func namesEveryPlaylistOfTheStream() async throws {
        let site = FakeMediaSite()
        site.set("/m.m3u8", """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",DEFAULT=YES,URI="en.m3u8"
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",URI="fr.m3u8"
        #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="s",URI="words.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1280x720,AUDIO="a"
        high.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=1500000,RESOLUTION=1280x720,AUDIO="a"
        low.m3u8
        """)
        let parts = ["en", "fr", "words", "high", "low"].map { site.url("/\($0).m3u8") }
        for name in ["en", "high"] { site.set("/\(name).m3u8", list(".ts")) }
        let media = try await inspect(site, "/m.m3u8")
        #expect(media.variants.count == 2)
        #expect(media.parts == parts)
        // Also when nothing can be downloaded.
        for name in ["en", "high"] { site.set("/\(name).m3u8", list(".ts", end: false)) }
        let live = try await inspect(site, "/m.m3u8")
        #expect(live.problem == .live && live.parts == parts)
    }

    @Test func soundOnlyStreamsShowTheirBitRates() async throws {
        let site = FakeMediaSite()
        site.set("/m.m3u8", """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=128000,CODECS="mp4a.40.2"
        a.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=256000,CODECS="mp4a.40.2"
        b.m3u8
        """)
        site.set("/a.m3u8", list(".aac"))
        site.set("/b.m3u8", list(".aac"))
        let media = try await inspect(site, "/m.m3u8", joiners: [FakeJoiner(["aac"])])
        #expect(media.isAudio)
        #expect(media.variants.map(\.label) == ["256 kbps", "128 kbps"])
        #expect(media.variants.map(\.container) == ["m4a", "m4a"])
        #expect(media.variants.first?.size == 1_280_000)
        #expect(try await inspect(site, "/m.m3u8").variants.first?.container == "aac")
    }

    @Test func aSinglePlaylistWithoutQualities() async throws {
        let site = FakeMediaSite()
        site.set("/v.m3u8", list(".ts"))
        site.set("/0.ts", String(repeating: "x", count: 100_000))
        let media = try await inspect(site, "/v.m3u8")
        #expect(media.variants.map(\.label) == ["Video TS"])
        #expect(media.variants.first?.size == 400_000)
    }

    @Test func readsAManifest() async throws {
        let site = FakeMediaSite()
        site.set("/m.mpd", """
        <MPD mediaPresentationDuration="PT100S"><Period>
        <AdaptationSet mimeType="video/mp4"><SegmentTemplate duration="10" media="$RepresentationID$-$Number$.m4s" initialization="i"/>
        <Representation id="v1" bandwidth="800000" width="640" height="360"/><Representation id="v2" bandwidth="1600000" width="1280" height="720"/></AdaptationSet>
        <AdaptationSet mimeType="audio/mp4"><SegmentTemplate duration="10" media="$RepresentationID$-$Number$.m4s" initialization="i"/>
        <Representation id="a" bandwidth="80000"/></AdaptationSet></Period></MPD>
        """, type: "application/dash+xml")
        let media = try await inspect(site, "/m.mpd")
        #expect(media.variants.map(\.label) == ["720p MP4", "360p MP4", "Audio M4A"])
        #expect(media.variants.map(\.size) == [21_000_000, 11_000_000, 1_000_000])
        #expect(media.variants.first?.source == .dash(manifest: site.url("/m.mpd"), videoID: "v2", audioID: "a"))
    }

    @Test func ordinaryFiles() async throws {
        let site = FakeMediaSite()
        site.set("/clip.mp4", String(repeating: "x", count: 200_000), type: "video/mp4")
        site.set("/song", String(repeating: "x", count: 300), type: "audio/mpeg")
        site.set("/archive.webm", "x", type: "application/octet-stream")
        let clip = try await inspect(site, "/clip.mp4")
        #expect(clip.variants.first.map { [$0.label, $0.container] } == ["Video MP4", "mp4"])
        #expect(clip.variants.first?.size == 200_000)
        #expect(clip.variants.first?.sizeIsEstimate == false)
        #expect(clip.variants.first?.source == .file(site.url("/clip.mp4")))
        let song = try await inspect(site, "/song")
        #expect(song.isAudio && song.variants.first?.label == "Audio MP3" && song.variants.first?.size == 300)
        #expect(try await inspect(site, "/archive.webm").variants.first?.label == "Video WebM")
    }

    @Test func aServerWithoutRangesStillTellsTheSize() async throws {
        let site = FakeMediaSite()
        site.state.withLock { $0.ignoresRanges = true }
        site.set("/clip.mp4", String(repeating: "x", count: 200_000), type: "video/mp4")
        #expect(try await inspect(site, "/clip.mp4").variants.first?.size == 200_000)
    }

    @Test func problemsAreReportedNotThrown() async throws {
        let site = FakeMediaSite()
        site.set("/locked.m3u8", list(".ts", before: #"#EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://x",KEYFORMAT="com.apple.streamingkeydelivery"\#n"#))
        site.set("/radio.m3u8", list(".aac", end: false))
        site.set("/page.mp4", "<html></html>", type: "text/html; charset=utf-8")
        site.set("/old.asf", "x", type: "video/x-ms-asf")
        site.set("/live", "x", type: "audio/mpeg")
        site.state.withLock { $0.extraHeaders["/live"] = ["icy-name": "Campus radio", "Content-Length": "none"]; $0.ignoresRanges = true }

        let locked = try await inspect(site, "/locked.m3u8")
        #expect(locked.problem == .protected && locked.variants.isEmpty)
        let radio = try await inspect(site, "/radio.m3u8")
        #expect(radio.problem == .live && radio.isAudio)
        #expect(try await inspect(site, "/page.mp4").problem == .unsupported)
        #expect(try await inspect(site, "/old.asf").problem == .unsupported)
        #expect(try await inspect(site, "/live").problem == .live)
        await #expect(throws: DownloadFailure.notFound) { try await inspect(site, "/missing.m3u8") }
    }

    @Test func cookiesStayWithTheirSite() async throws {
        let site = FakeMediaSite()
        site.set("/m.m3u8", "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=8000,RESOLUTION=640x360\nhttps://cdn.example.net/v.m3u8")
        site.set("/v.m3u8", list(".ts"))
        let context = RequestContext(referrer: "https://example.org/8", cookies: "session=1")
        let media = try await inspect(site, "/m.m3u8", context: context)
        #expect(site.headers("/m.m3u8")["Cookie"] == "session=1")
        #expect(site.headers("/v.m3u8")["Cookie"] == nil)
        #expect(site.headers("/v.m3u8")["Referer"] == "https://example.org/")
        // `run` would take the other site for the owner of the cookies.
        #expect(media.context.cookies == nil)
        site.set("/m2.m3u8", "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=8000,RESOLUTION=640x360\nv.m3u8")
        #expect(try await inspect(site, "/m2.m3u8", context: context).context.cookies == "session=1")
    }

    @Test func aPageOnTheInternetCannotReachTheHomeNetwork() async throws {
        for address in ["http://192.168.1.1/v.m3u8", "http://localhost:8080/v.m3u8"] {
            let site = FakeMediaSite()
            site.set("/m.m3u8", "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=8000,RESOLUTION=640x360\n\(address)")
            site.set("/v.m3u8", list(".ts"))
            #expect(try await inspect(site, "/m.m3u8").problem == .unsupported)
            #expect(site.count("/v.m3u8") == 0)
        }
        // A stream that itself comes from a server at home may name others there.
        let home = FakeMediaSite("http://192.168.1.20:8096")
        home.set("/m.m3u8", "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=8000,RESOLUTION=640x360\nhttp://nas.local/v.m3u8")
        home.set("/v.m3u8", list(".ts"))
        #expect(try await inspect(home, "/m.m3u8").variants.count == 1)
    }

    @Test(arguments: [
        ("localhost", true), ("app.localhost", true), ("NAS.local", true), ("nas.local.", true), ("127.0.0.1", true), ("127.1", true),
        ("2130706433", true), ("0.0.0.0", true), ("10.1.2.3", true), ("172.16.0.1", true), ("172.31.255.1", true), ("192.168.0.1", true),
        ("169.254.169.254", true), ("[::1]", true), ("[::ffff:127.0.0.1]", true), ("[fe80::1]", true), ("[fd12::1]", true),
        ("172.32.0.1", false), ("172.15.0.1", false), ("192.169.0.1", false), ("11.0.0.1", false), ("8.8.8.8", false),
        ("[2606:4700::1111]", false), ("example.org", false), ("local.example.org", false), ("10.example.org", false),
    ])
    func homeNetworkAddresses(host: String, isInside: Bool) throws {
        #expect(try #require(URL(string: "http://\(host):8080/a.ts")).isInHomeNetwork == isInside)
    }

    @Test func asksForTheCurrentProxy() async throws {
        let site = FakeMediaSite()
        site.set("/clip.mp4", "x", type: "video/mp4")
        let used = Mutex<[ProxySettings]>([])
        let wanted = ProxySettings(mode: .custom, server: "proxy.example.org")
        let fetcher = MediaFetcher(limiter: CountingLimiter(), joiners: [], proxy: { (wanted, "secret") }, retryDelay: { _ in .zero }) { proxy, password, _, _ in
            #expect(password == "secret")
            used.withLock { $0.append(proxy) }
            return site
        }
        _ = try await fetcher.inspect(site.url("/clip.mp4"), title: "", page: nil, context: .init())
        #expect(used.withLock { $0 } == [wanted])
    }
}
