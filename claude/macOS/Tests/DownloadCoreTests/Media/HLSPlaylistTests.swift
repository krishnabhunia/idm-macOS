import Foundation
import Testing
@testable import DownloadCore

@Suite struct HLSPlaylistTests {
    private let base = URL(string: "https://cdn.example.org/show/master.m3u8?token=1")!

    private func media(_ text: String) throws -> HLSMedia {
        guard case .media(let media) = try HLSPlaylist(Data(text.utf8), base: base) else { throw MediaProblem.unsupported }
        return media
    }
    private func master(_ text: String) throws -> HLSMaster {
        guard case .master(let master) = try HLSPlaylist(Data(text.utf8), base: base) else { throw MediaProblem.unsupported }
        return master
    }

    @Test func readsQualitiesAndTheirSound() throws {
        let master = try master("""
        #EXTM3U
        #EXT-X-VERSION:6
        #EXT-X-INDEPENDENT-SEGMENTS
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="low",NAME="English",LANGUAGE="en",AUTOSELECT=YES,URI="audio/low.m3u8"
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="high",NAME="Commentary, long",AUTOSELECT=YES,URI="audio/talk.m3u8"
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="high",NAME="English",DEFAULT=YES,AUTOSELECT=YES,URI="audio/high.m3u8"
        #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English",URI="subs/en.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=5200000,AVERAGE-BANDWIDTH=4800000,CODECS="avc1.640028,mp4a.40.2",RESOLUTION=1920x1080,AUDIO="high"
        video/1080.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=900000,CODECS="avc1.42c01e,mp4a.40.2",RESOLUTION=360x640,AUDIO="low"
        https://other.example.net/360.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=64000,CODECS="mp4a.40.5"
        sound.m3u8
        #EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=80000,RESOLUTION=640x360,URI="iframes.m3u8"
        """)
        #expect(master.variants.count == 3)
        let first = master.variants[0]
        #expect(first.url.absoluteString == "https://cdn.example.org/show/video/1080.m3u8")
        #expect(first.height == 1080)
        #expect(first.bitrate == 4_800_000)
        #expect(first.codecs == ["avc1.640028", "mp4a.40.2"])
        #expect(master.audioURL(for: first)?.path == "/show/audio/high.m3u8")
        // An upright picture is named by its short side.
        #expect(master.variants[1].height == 360)
        #expect(master.audioURL(for: master.variants[1])?.path == "/show/audio/low.m3u8")
        #expect(master.variants[2].isAudioOnly)
        #expect(master.audioURL(for: master.variants[2]) == nil)
        #expect(!master.isProtected)
        // Players load these too, so none of them is another video.
        #expect(master.parts.map(\.lastPathComponent)
            == ["low.m3u8", "talk.m3u8", "high.m3u8", "en.m3u8", "1080.m3u8", "360.m3u8", "sound.m3u8", "iframes.m3u8"])
    }

    @Test func soundInsideTheVideoHasNoPlaylistOfItsOwn() throws {
        let master = try master("""
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Main",DEFAULT=YES
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Other",URI="other.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=900000,RESOLUTION=640x360,AUDIO="a"
        v.m3u8
        """)
        #expect(master.audioURL(for: master.variants[0]) == nil)
    }

    @Test func readsPieces() throws {
        let media = try media("""
        \u{FEFF}#EXTM3U\r
        #EXT-X-TARGETDURATION:6\r
        #EXT-X-MEDIA-SEQUENCE:7\r
        #EXT-X-PLAYLIST-TYPE:VOD\r
        #EXTINF:6.006,Some title, with comma\r
        one.ts?sig=a%2Fb\r
        #EXTINF:4,\r
        /two.ts\r
        #EXT-X-ENDLIST\r
        """)
        #expect(media.pieces.map(\.url.absoluteString) == ["https://cdn.example.org/show/one.ts?sig=a%2Fb", "https://cdn.example.org/two.ts"])
        #expect(media.pieces.map(\.start) == [0, 6.006])
        #expect(media.pieces.map(\.duration) == [6.006, 4])
        #expect(media.type == "ts")
        #expect(!media.isLive)
        try media.check()
    }

    @Test func byteRangesFollowEachOther() throws {
        let media = try media("""
        #EXTM3U
        #EXT-X-MAP:URI="all.mp4",BYTERANGE="700@0"
        #EXTINF:4,
        #EXT-X-BYTERANGE:1000@700
        all.mp4
        #EXTINF:4,
        #EXT-X-BYTERANGE:500
        all.mp4
        #EXTINF:4,
        #EXT-X-BYTERANGE:20
        other.mp4
        #EXT-X-ENDLIST
        """)
        #expect(media.pieces.map(\.range) == [0...699, 700...1699, 1700...2199, 0...19])
        #expect(media.pieces.map(\.isInit) == [true, false, false, false])
        #expect(media.type == "mp4")
        #expect(MediaTrack(kind: .video, type: "mp4", pieces: media.pieces).knownSize == 2220)
    }

    @Test func discontinuitiesStartNewSections() throws {
        let media = try media("""
        #EXTM3U
        #EXT-X-DISCONTINUITY
        #EXT-X-MAP:URI="a.mp4"
        #EXTINF:2,
        1.m4s
        #EXT-X-DISCONTINUITY
        #EXT-X-MAP:URI="ad.mp4"
        #EXTINF:2,
        2.m4s
        #EXT-X-DISCONTINUITY
        #EXT-X-MAP:URI="ad.mp4"
        #EXTINF:2,
        3.m4s
        #EXT-X-ENDLIST
        """)
        #expect(media.pieces.map(\.url.lastPathComponent) == ["a.mp4", "1.m4s", "ad.mp4", "2.m4s", "3.m4s"])
        #expect(media.pieces.map(\.section) == [0, 0, 1, 1, 2])
    }

    @Test func plainEncryptionUsesTheGivenOrThePieceNumberAsVector() throws {
        let media = try media("""
        #EXTM3U
        #EXT-X-MEDIA-SEQUENCE:258
        #EXTINF:2,
        clear.ts
        #EXT-X-KEY:METHOD=AES-128,URI="key.bin"
        #EXTINF:2,
        a.ts
        #EXT-X-KEY:METHOD=AES-128,URI="https://keys.example.org/2",IV=0x000102030405060708090A0B0C0D0E0F,KEYFORMAT="identity"
        #EXTINF:2,
        b.ts
        #EXT-X-KEY:METHOD=NONE
        #EXTINF:2,
        c.ts
        #EXT-X-ENDLIST
        """)
        let keys = media.pieces.map(\.key)
        #expect(keys[0] == nil && keys[3] == nil)
        #expect(keys[1]?.url.path == "/show/key.bin")
        #expect(keys[1]?.iv == [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 3])
        #expect(keys[2]?.iv == Array(0...15))
        #expect(!media.isProtected)
        if PieceCipher.isAvailable {
            try media.check()
        } else {
            #expect(throws: MediaProblem.unsupported) { try media.check() }
        }
    }

    @Test(arguments: [
        #"METHOD=SAMPLE-AES,URI="skd://1",KEYFORMAT="com.apple.streamingkeydelivery",KEYFORMATVERSIONS="1""#,
        #"METHOD=AES-128,URI="https://k.example.org",KEYFORMAT="urn:uuid:edef8ba9-79d6-4ace-a3c8-27dcd51d21ed""#,
        #"METHOD=SAMPLE-AES-CTR,URI="data:text/plain;base64,AAAA""#,
        #"METHOD=AES-128,URI="custom://key""#,
    ])
    func copyProtectionIsRefused(key: String) throws {
        let text = "#EXTM3U\n#EXT-X-KEY:\(key)\n#EXTINF:2,\na.ts\n"
        // Also when it is live: "Protected" says more.
        #expect(throws: MediaProblem.protected) { try media(text).check() }
        #expect(throws: MediaProblem.protected) { try media(text + "#EXT-X-ENDLIST").check() }
    }

    @Test func protectionCanStandInTheMasterPlaylist() throws {
        #expect(try master("""
        #EXTM3U
        #EXT-X-SESSION-KEY:METHOD=SAMPLE-AES,URI="skd://1",KEYFORMAT="com.apple.streamingkeydelivery"
        #EXT-X-STREAM-INF:BANDWIDTH=1
        a.m3u8
        """).isProtected)
    }

    @Test func aPlaylistWithoutEndIsLive() throws {
        #expect(throws: MediaProblem.live) { try media("#EXTM3U\n#EXTINF:2,\na.ts\n").check() }
        #expect(throws: MediaProblem.live) { try media("#EXTM3U\n#EXT-X-TARGETDURATION:2\n") }
    }

    @Test(arguments: [
        "<html>#EXTM3U</html>",
        "#EXTM3U\n#EXT-X-ENDLIST",
        "#EXTM3U\n#EXTINF:2,\nfile:///etc/passwd\n#EXT-X-ENDLIST",
        "#EXTM3U\n#EXTINF:2,\n#EXT-X-BYTERANGE:-5@3\na.ts\n#EXT-X-ENDLIST",
        "#EXTM3U\n#EXTINF:2,\nwords.vtt\n#EXT-X-ENDLIST",
        "#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"k\",IV=0x12\n#EXTINF:2,\na.ts\n#EXT-X-ENDLIST",
    ])
    func refusesWhatItCannotRead(text: String) {
        #expect(throws: MediaProblem.unsupported) { try media(text) }
    }

    #if canImport(CommonCrypto)
    @Test func decryptsAPiece() throws {
        // Made with: printf 'a piece of a stream' | openssl enc -aes-128-cbc -K 000102..0f -iv 0f0e..00
        let secret = Data(base64Encoded: "aXwDOl83Nqk3gBWsHwqeClUs3mY1WvBtPOCv7me49y8=")!
        #expect(try PieceCipher.decrypt(secret, key: Array(0...15), iv: Array((0...15).reversed())) == Data("a piece of a stream".utf8))
        #expect(throws: DownloadFailure.self) { try PieceCipher.decrypt(secret.dropLast(3), key: Array(0...15), iv: Array(0...15)) }
    }
    #endif
}
