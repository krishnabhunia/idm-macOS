import Foundation
import Testing
@testable import DownloadCore

@Suite struct DASHManifestTests {
    private let base = URL(string: "https://cdn.example.org/dash/show.mpd")!

    private func manifest(_ text: String) throws -> DASHManifest { try DASHManifest(Data(text.utf8), base: base) }
    private func mpd(_ body: String, attributes: String = #"type="static" mediaPresentationDuration="PT10S""#) -> String {
        #"<?xml version="1.0"?><MPD xmlns="urn:mpeg:dash:schema:mpd:2011" xmlns:cenc="urn:mpeg:cenc:2013" \#(attributes)>\#(body)</MPD>"#
    }

    @Test func numberedPiecesWithNestedAddresses() throws {
        let manifest = try manifest(mpd("""
        <BaseURL>https://files.example.org/a/</BaseURL>
        <Period><BaseURL>b/</BaseURL>
          <AdaptationSet contentType="video" mimeType="video/mp4">
            <SegmentTemplate timescale="1000" duration="4000" startNumber="5" media="$RepresentationID$/$Number%05d$_$Bandwidth$.m4s" initialization="$RepresentationID$/init$$.mp4"/>
            <Representation id="low" bandwidth="1000000" width="1280" height="720" codecs="avc1.64001f"/>
            <Representation id="high" bandwidth="4000000" width="1920" height="1080" codecs="avc1.640028"/>
          </AdaptationSet>
        </Period>
        """))
        #expect(manifest.videos.map(\.id) == ["high", "low"])
        #expect(manifest.videos.first?.height == 1080)
        #expect(manifest.duration == 10)
        let track = try manifest.track(.video, id: "high")
        #expect(track.pieces.map(\.url.absoluteString) == [
            "https://files.example.org/a/b/high/init$.mp4", "https://files.example.org/a/b/high/00005_4000000.m4s",
            "https://files.example.org/a/b/high/00006_4000000.m4s", "https://files.example.org/a/b/high/00007_4000000.m4s",
        ])
        #expect(track.pieces.map(\.start) == [0, 0, 4, 8])
        #expect(track.pieces[0].isInit)
    }

    @Test func aRoundedTotalDoesNotAddAPiece() throws {
        let manifest = try manifest(mpd("""
        <Period><AdaptationSet mimeType="audio/mp4"><SegmentTemplate duration="5" media="$Number$.m4s"/>
        <Representation id="a" bandwidth="1"/></AdaptationSet></Period>
        """, attributes: #"mediaPresentationDuration="PT0H0M10.004S""#))
        #expect(try manifest.track(.audio, id: "a").pieces.count == 2)
        #expect(manifest.isAudio)
    }

    @Test func timelineWithRepeats() throws {
        let manifest = try manifest(mpd("""
        <Period><AdaptationSet contentType="audio" mimeType="audio/mp4">
          <SegmentTemplate timescale="100" presentationTimeOffset="1000" media="t$Time$.m4s" initialization="i.mp4">
            <SegmentTimeline><S t="1000" d="200" r="1"/><S d="100" r="-1"/><S t="1700" d="150" r="-1"/></SegmentTimeline>
          </SegmentTemplate>
          <Representation id="a" bandwidth="128000"/>
        </AdaptationSet></Period>
        """))
        let pieces = try manifest.track(.audio, id: "a").pieces.dropFirst()
        #expect(pieces.map(\.url.lastPathComponent)
            == ["t1000.m4s", "t1200.m4s", "t1400.m4s", "t1500.m4s", "t1600.m4s", "t1700.m4s", "t1850.m4s"])
        #expect(pieces.map(\.start) == [0, 2, 4, 5, 6, 7, 8.5])
    }

    @Test func listsAndByteRanges() throws {
        let manifest = try manifest(mpd("""
        <Period><AdaptationSet mimeType="video/mp4"><Representation id="v" bandwidth="1" height="360" width="640">
          <BaseURL>all.mp4</BaseURL>
          <SegmentList timescale="1" duration="5"><Initialization range="0-99"/>
            <SegmentURL mediaRange="100-199"/><SegmentURL mediaRange="200-250"/></SegmentList>
        </Representation></AdaptationSet></Period>
        """))
        let pieces = try manifest.track(.video, id: "v").pieces
        #expect(pieces.map(\.range) == [0...99, 100...199, 200...250])
        #expect(pieces.allSatisfy { $0.url.path == "/dash/all.mp4" })
    }

    @Test func oneFileForEachQuality() throws {
        let manifest = try manifest(mpd("""
        <Period><AdaptationSet mimeType="video/mp4"><Representation id="v" bandwidth="1">
          <BaseURL>v.mp4</BaseURL><SegmentBase indexRange="800-1200"><Initialization range="0-799"/></SegmentBase>
        </Representation></AdaptationSet>
        <AdaptationSet mimeType="audio/mp4"><Representation id="a" bandwidth="1"><BaseURL>a.mp4</BaseURL></Representation></AdaptationSet></Period>
        """))
        #expect(try manifest.track(.video, id: "v").pieces.map(\.isWholeFile) == [true])
        #expect(try manifest.track(.audio, id: "a").pieces.first?.url.path == "/dash/a.mp4")
    }

    private func periods(secondCodecs: String) -> String {
        mpd("""
        <Period duration="PT4S"><AdaptationSet mimeType="video/mp4" codecs="avc1.64001f"><SegmentTemplate duration="2" media="a$Number$.m4s"/>
          <Representation id="1" bandwidth="1" width="640" height="360"/></AdaptationSet></Period>
        <Period duration="PT6S"><AdaptationSet mimeType="video/mp4" codecs="\(secondCodecs)"><SegmentTemplate duration="3" media="b$Number$.m4s"/>
          <Representation id="7" bandwidth="1" width="640" height="360"/></AdaptationSet></Period>
        """)
    }

    @Test func periodsFollowEachOther() throws {
        let manifest = try manifest(periods(secondCodecs: "avc1.64001f"))
        let pieces = try manifest.track(.video, id: "1").pieces
        #expect(pieces.map(\.url.lastPathComponent) == ["a1.m4s", "a2.m4s", "b1.m4s", "b2.m4s"])
        #expect(pieces.map(\.start) == [0, 2, 4, 7])
        #expect(pieces.map(\.section) == [0, 0, 1, 1])
        #expect(manifest.duration == 10)
    }

    @Test func periodsWithOtherCodecsAreNotSupported() throws {
        let manifest = try manifest(periods(secondCodecs: "hvc1.1.6.L93.B0"))
        #expect(throws: MediaProblem.unsupported) { try manifest.track(.video, id: "1") }
    }

    @Test func protectedAndLive() throws {
        let set = #"<Period><AdaptationSet mimeType="video/mp4">%@<Representation id="v"/></AdaptationSet></Period>"#
        let secret = set.replacingOccurrences(of: "%@", with: #"<ContentProtection schemeIdUri="urn:mpeg:dash:mp4protection:2011" value="cenc" cenc:default_KID="1"/>"#)
        #expect(throws: MediaProblem.protected) { try manifest(mpd(secret)).check() }
        #expect(throws: MediaProblem.live) {
            try manifest(mpd(set.replacingOccurrences(of: "%@", with: ""), attributes: #"type="dynamic" minimumUpdatePeriod="PT2S""#)).check()
        }
    }

    @Test func picksTheMainSoundAndPrefersMP4() throws {
        let manifest = try manifest(mpd("""
        <Period>
          <AdaptationSet mimeType="audio/mp4"><Role schemeIdUri="urn:mpeg:dash:role:2011" value="commentary"/><Representation id="talk" bandwidth="900"/></AdaptationSet>
          <AdaptationSet mimeType="audio/webm"><Representation id="opus" bandwidth="999"/></AdaptationSet>
          <AdaptationSet mimeType="audio/mp4"><Role schemeIdUri="urn:mpeg:dash:role:2011" value="main"/>
            <Representation id="a1" bandwidth="64000"/><Representation id="a2" bandwidth="128000"/></AdaptationSet>
          <AdaptationSet mimeType="video/webm"><Representation id="vp9" bandwidth="5"/></AdaptationSet>
          <AdaptationSet mimeType="application/ttml+xml"><Representation id="subs"/></AdaptationSet>
        </Period>
        """))
        #expect(manifest.audios.map(\.id) == ["a2", "a1"])
        #expect(manifest.videos.map(\.id) == ["vp9"])
    }

    @Test(arguments: ["not xml", "<rss/>", "<MPD type=\"static\"/>",
                      "<MPD mediaPresentationDuration=\"PT4S\"><Period xlink:href=\"x\" xmlns:xlink=\"http://www.w3.org/1999/xlink\"/></MPD>"])
    func refusesOtherFiles(text: String) {
        #expect(throws: MediaProblem.unsupported) { try manifest(text) }
    }

    @Test(arguments: [("PT1H2M3.5S", 3723.5), ("P1DT1S", 86401), ("PT0S", 0)])
    func durations(text: String, seconds: Double) { #expect(DASHManifest.seconds(text) == seconds) }

    @Test func hugeNumbersDoNotCrash() throws {
        for attribute in [#"duration="1" timescale="99999999999999""#, #"duration="9223372036854775807""#, #"duration="1" startNumber="9223372036854775807""#] {
            let manifest = try manifest(mpd("""
            <Period><AdaptationSet mimeType="video/mp4"><SegmentTemplate \(attribute) media="$Number$.m4s"/><Representation id="v"/></AdaptationSet></Period>
            """))
            _ = try? manifest.track(.video, id: "v")
        }
    }
}
