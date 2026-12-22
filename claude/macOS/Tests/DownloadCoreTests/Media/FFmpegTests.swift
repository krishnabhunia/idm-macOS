import Foundation
import Testing
@testable import DownloadCore

private let ffmpegFolders = FFmpegJoiner.usualFolders + ["/usr/bin"]
private let ffmpeg = FFmpegJoiner.installedURL(in: ffmpegFolders)
private let ffprobe = ffmpeg.map { $0.deletingLastPathComponent().appendingPathComponent("ffprobe") }
    .flatMap { FileManager.default.isExecutableFile(atPath: $0.path) ? $0 : nil }

@Suite struct FFmpegJoinerTests {
    @Test func isFoundOnlyWhereItIsInstalled() async throws {
        let folder = try MediaTestFolder()
        #expect(FFmpegJoiner.installedURL(in: [folder.url.path]) == nil)
        #expect(await !FFmpegJoiner(folders: [folder.url.path]).canJoin(pieceType: "ts", hasSeparateAudio: false, container: "mp4"))
        #expect(FileManager.default.createFile(atPath: folder.file("ffmpeg").path, contents: Data(), attributes: [.posixPermissions: 0o755]))
        #expect(FFmpegJoiner.installedURL(in: ["/nowhere", folder.url.path])?.path == folder.file("ffmpeg").path)
        let joiner = FFmpegJoiner(folders: [folder.url.path])
        #expect(await joiner.canJoin(pieceType: "ts", hasSeparateAudio: true, container: "mp4"))
        #expect(await joiner.canJoin(pieceType: "webm", hasSeparateAudio: true, container: "webm"))
        #expect(await !joiner.canJoin(pieceType: "mp4", hasSeparateAudio: true, container: "webm"))
        #expect(await !joiner.canJoin(pieceType: "asf", hasSeparateAudio: false, container: "mp4"))
    }

    private func script(_ text: String, in folder: MediaTestFolder) throws -> FFmpegJoiner {
        try Data("#!/bin/sh\n\(text)\n".utf8).write(to: folder.file("ffmpeg"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.file("ffmpeg").path)
        return FFmpegJoiner(folders: [folder.url.path])
    }

    @Test func tellsTheLastLineOfAnError() async throws {
        let folder = try MediaTestFolder()
        let joiner = try script("echo first >&2; echo 'whole-video.ts: Invalid data' >&2; exit 1", in: folder)
        await #expect(throws: DownloadFailure.joiningFailed("whole-video.ts: Invalid data")) {
            try await joiner.join(video: folder.file("v.ts"), audio: nil, output: folder.file("out.mp4"))
        }
    }

    @Test func cancellingStopsTheProcess() async throws {
        let folder = try MediaTestFolder()
        let joiner = try script("echo $$ > '\(folder.file("pid").path)'; exec sleep 60", in: folder)
        let task = Task { try await joiner.join(video: folder.file("v.ts"), audio: nil, output: folder.file("out.mp4")) }
        var process: Int32?
        while process == nil {
            try await Task.sleep(for: .milliseconds(10))
            process = (try? String(contentsOf: folder.file("pid"), encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(kill(process!, 0) == -1)
        #expect(!FileManager.default.fileExists(atPath: folder.file("out.mp4").path))
    }
}

/// Real streams made, joined and checked by FFmpeg. Skipped where it is not installed.
@Suite(.enabled(if: ffmpeg != nil && ffprobe != nil, "FFmpeg is not installed"))
struct RealStreamTests {
    struct Facts { var video: String?; var audio: String?; var duration: Double; var startDifference: Double; var format: String }

    @discardableResult
    private static func run(_ tool: URL?, _ arguments: [String], in folder: URL) throws -> String {
        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = tool
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let problem = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0, problem.isEmpty else { throw DownloadFailure.other(problem) }
        return text
    }

    /// Six seconds of a test picture with a tone.
    private static let source = [
        "-v", "error", "-f", "lavfi", "-i", "testsrc=size=320x180:rate=25:duration=6",
        "-f", "lavfi", "-i", "sine=frequency=440:duration=6",
        "-c:v", "libx264", "-preset", "ultrafast", "-g", "50", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "64k",
    ]

    private func make(_ arguments: [String]) throws -> MediaTestFolder {
        let folder = try MediaTestFolder()
        try Self.run(ffmpeg, Self.source + arguments, in: folder.url)
        return folder
    }

    /// Also decodes everything, which fails on damaged or badly timed pieces.
    private func facts(_ file: URL) throws -> Facts {
        let folder = file.deletingLastPathComponent()
        let text = try Self.run(ffprobe, ["-v", "error", "-of", "default=nw=1:nk=0", "-show_entries",
                                          "stream=codec_type,codec_name,start_time:format=duration,format_name", file.path], in: folder)
        try Self.run(ffmpeg, ["-nostdin", "-v", "error", "-xerror", "-i", file.path, "-f", "null", "-"], in: folder)
        var codecs: [String: String] = [:], starts: [String: Double] = [:], result = Facts(duration: 0, startDifference: 0, format: "")
        var codec = "", kind = ""
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "codec_name": codec = parts[1]
            case "codec_type": kind = parts[1]; codecs[kind] = codec
            case "start_time": starts[kind] = Double(parts[1])
            case "duration": result.duration = Double(parts[1]) ?? 0
            case "format_name": result.format = parts[1]
            default: break
            }
        }
        result.video = codecs["video"]
        result.audio = codecs["audio"]
        result.startDifference = (starts["audio"] ?? 0) - (starts["video"] ?? 0)
        return result
    }

    private func site(_ folder: MediaTestFolder) throws -> FakeMediaSite {
        let site = FakeMediaSite()
        try site.add(folder: folder.url, at: "")
        return site
    }

    /// Inspects, then downloads the variant with this label.
    private func download(_ path: String, _ label: String, from site: FakeMediaSite, into folder: MediaTestFolder,
                          joiners: [any MediaJoining] = [FFmpegJoiner(folders: ffmpegFolders)]) async throws -> URL {
        let fetcher = MediaFetcher(site: site, joiners: joiners)
        let media = try await fetcher.inspect(site.url(path), title: "", page: nil, context: .init())
        let variant = try #require(media.variants.first { $0.label == label }, "\(media)")
        return try await fetcher.run(mediaRequest(variant.source, container: variant.container, in: folder)) { _ in }
    }

    private func expect(_ file: URL, video: String? = "h264", audio: String? = "aac", seconds: Double = 6,
                        _ location: SourceLocation = #_sourceLocation) throws {
        let facts = try facts(file)
        #expect(facts.video == video, sourceLocation: location)
        #expect(facts.audio == audio, sourceLocation: location)
        #expect(abs(facts.duration - seconds) < 0.25, "\(facts.duration)", sourceLocation: location)
        #expect(abs(facts.startDifference) < 0.05, "\(facts.startDifference)", sourceLocation: location)
        #expect(facts.format.contains(file.pathExtension == "ts" ? "mpegts" : "mp4"), sourceLocation: location)
    }

    @Test func transportStream() async throws {
        let made = try make(["-f", "hls", "-hls_time", "2", "-hls_playlist_type", "vod", "-master_pl_name", "m.m3u8", "v.m3u8"])
        let site = try site(made), folder = try MediaTestFolder()
        let file = try await download("/m.m3u8", "180p MP4", from: site, into: folder)
        #expect(file.pathExtension == "mp4")
        try expect(file)
        // The index comes before the pictures, so that players can start at once.
        let bytes = try Data(contentsOf: file)
        let index = try #require(bytes.range(of: Data("moov".utf8))), pictures = try #require(bytes.range(of: Data("mdat".utf8)))
        #expect(index.lowerBound < pictures.lowerBound)
        try expect(try await download("/m.m3u8", "180p TS", from: site, into: folder, joiners: []))
    }

    private func separate(_ type: String) throws -> MediaTestFolder {
        let made = try MediaTestFolder()
        for index in 0..<2 {
            try FileManager.default.createDirectory(at: made.file("s\(index)"), withIntermediateDirectories: true)
        }
        try Self.run(ffmpeg, Self.source + ["-map", "0:v", "-map", "1:a", "-f", "hls", "-hls_time", "2", "-hls_playlist_type", "vod",
                                            "-hls_segment_type", type, "-master_pl_name", "m.m3u8",
                                            "-var_stream_map", "v:0,agroup:a a:0,agroup:a,default:yes", "s%v/list.m3u8"], in: made.url)
        return made
    }

    @Test(arguments: ["fmp4", "mpegts"])
    func pictureAndSoundInSeparatePlaylists(type: String) async throws {
        let made = try separate(type), folder = try MediaTestFolder(), site = FakeMediaSite()
        let master = ["m.m3u8", "s0/m.m3u8"].map(made.file).first { FileManager.default.fileExists(atPath: $0.path) }
        let lists = master?.deletingLastPathComponent()
        try site.add(folder: made.file("s0"), at: "/s0")
        try site.add(folder: made.file("s1"), at: "/s1")
        // FFmpeg versions put the main playlist in different places.
        site.set("/m.m3u8", try String(contentsOf: #require(master), encoding: .utf8)
            .replacingOccurrences(of: lists?.lastPathComponent == "s0" ? "../" : "./", with: ""))
        try expect(try await download("/m.m3u8", "180p MP4", from: site, into: folder))
        let sound = try await download("/m.m3u8", "Audio M4A", from: site, into: folder)
        #expect(sound.pathExtension == "m4a")
        try expect(sound, video: nil)
    }

    @Test func soundThatStartsLaterStaysLater() async throws {
        let made = try MediaTestFolder()
        try Self.run(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "testsrc=size=320x180:rate=25:duration=3",
                              "-itsoffset", "0.6", "-f", "lavfi", "-i", "sine=duration=2.4", "-c:v", "libx264", "-c:a", "aac",
                              "-f", "mpegts", "both.ts"], in: made.url)
        try Self.run(ffmpeg, ["-v", "error", "-copyts", "-i", "both.ts", "-map", "0:v", "-c", "copy", "-muxdelay", "0", "v.ts",
                              "-map", "0:a", "-c", "copy", "-muxdelay", "0", "a.ts"], in: made.url)
        let output = made.file("out.mp4")
        try await FFmpegJoiner(folders: ffmpegFolders).join(video: made.file("v.ts"), audio: made.file("a.ts"), output: output)
        let difference = try facts(output).startDifference
        #expect(abs(difference - 0.6) < 0.1, "\(difference)")
    }

    private func dash(_ options: [String] = []) throws -> MediaTestFolder {
        try make(["-f", "dash", "-seg_duration", "2", "-adaptation_sets", "id=0,streams=v id=1,streams=a"] + options + ["m.mpd"])
    }

    @Test(arguments: [["-use_timeline", "1"], ["-use_timeline", "0"], ["-single_file", "1"]])
    func dashManifest(options: [String]) async throws {
        let folder = try MediaTestFolder(), site = try site(dash(options))
        try expect(try await download("/m.mpd", "180p MP4", from: site, into: folder))
        try expect(try await download("/m.mpd", "Audio M4A", from: site, into: folder), video: nil)
        // Fragments written one after another play without a joiner.
        try expect(try await download("/m.mpd", "Audio M4A", from: site, into: folder, joiners: []), video: nil)
    }

    @Test func periodsWhoseTimesStartAgain() async throws {
        let made = try dash(["-use_timeline", "0"]), folder = try MediaTestFolder()
        let site = try site(made)
        let text = try String(contentsOf: made.file("m.mpd"), encoding: .utf8)
        let start = try #require(text.range(of: "<Period")).lowerBound, end = try #require(text.range(of: "</Period>")).upperBound
        let inside = try #require(text[start..<end].firstIndex(of: ">"))
        let period = "<Period duration=\"PT6S\"" + text[inside..<end]
        site.set("/m.mpd", text[..<start].replacingOccurrences(of: "PT6.", with: "PT12.") + period + period + text[end...])
        try expect(try await download("/m.mpd", "180p MP4", from: site, into: folder), seconds: 12)
    }

    @Test(arguments: ["mpegts", "fmp4"])
    func discontinuity(type: String) async throws {
        let made = try make(["-f", "hls", "-hls_time", "2", "-hls_playlist_type", "vod", "-hls_segment_type", type, "v.m3u8"])
        let site = try site(made), folder = try MediaTestFolder()
        let lines = try String(contentsOf: made.file("v.m3u8"), encoding: .utf8).split(separator: "\n").map(String.init)
        let body = lines.dropFirst().filter { $0 != "#EXT-X-ENDLIST" }
        site.set("/v.m3u8", (["#EXTM3U"] + body + ["#EXT-X-DISCONTINUITY"] + body + ["#EXT-X-DISCONTINUITY"] + body + ["#EXT-X-ENDLIST"])
            .joined(separator: "\n"))
        let label = type == "fmp4" ? "180p MP4" : "Video MP4"
        try expect(try await download("/v.m3u8", label, from: site, into: folder), seconds: 18)
    }

    @Test func partsWithAnotherPictureSizeAreRefused() async throws {
        let first = try make(["-f", "hls", "-hls_playlist_type", "vod", "-hls_segment_type", "fmp4", "v.m3u8"])
        let second = try make(["-s", "160x90", "-f", "hls", "-hls_playlist_type", "vod", "-hls_segment_type", "fmp4", "v.m3u8"])
        let site = FakeMediaSite(), folder = try MediaTestFolder()
        try site.add(folder: first.url, at: "/1")
        try site.add(folder: second.url, at: "/2")
        let parts = (1...2).map { "#EXT-X-MAP:URI=\"\($0)/init.mp4\"\n#EXTINF:6,\n\($0)/v0.m4s\n" }
        site.set("/v.m3u8", "#EXTM3U\n" + parts.joined(separator: "#EXT-X-DISCONTINUITY\n") + "#EXT-X-ENDLIST\n")
        await #expect(throws: DownloadFailure.unsupportedMedia("This kind of stream is not supported.")) {
            try await download("/v.m3u8", "180p MP4", from: site, into: folder)
        }
        // Only the headers were needed to find out. (`inspect` asked for the start of the first piece.)
        #expect(site.count("/2/v0.m4s") == 0)
    }

    @Test(.enabled(if: PieceCipher.isAvailable, "Decryption needs CommonCrypto"))
    func encryptedPieces() async throws {
        let made = try MediaTestFolder()
        try Data((0..<16).map { UInt8($0 * 7) }).write(to: made.file("key.bin"))
        try Data("key.bin\nkey.bin\n".utf8).write(to: made.file("key.txt"))
        try Self.run(ffmpeg, Self.source + ["-f", "hls", "-hls_time", "2", "-hls_playlist_type", "vod",
                                            "-hls_key_info_file", "key.txt", "v.m3u8"], in: made.url)
        let folder = try MediaTestFolder()
        try expect(try await download("/v.m3u8", "Video MP4", from: try site(made), into: folder))
    }
}
