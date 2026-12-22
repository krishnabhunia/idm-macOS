import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// A finished (static) DASH presentation: an MPD file (ISO/IEC 23009-1).
struct DASHManifest: Sendable {
    struct Representation: Sendable {
        var id: String
        var kind: MediaTrack.Kind
        /// mp4 or webm
        var type: String
        var codecs: [String]
        var bitrate: Int?
        var height: Int?
        /// Position of its adaptation set, and whether that set is the main one.
        var set: Int
        var isMain: Bool
        /// The elements that describe it, outermost first: Period, AdaptationSet, Representation.
        fileprivate var chain: [Element]
        fileprivate var base: URL

        /// True when the picture file already has sound.
        var hasSound: Bool { kind == .video && codecs.contains(where: MediaCodecs.isAudio) }
    }
    struct Period: Sendable {
        var start: Double
        var duration: Double?
        var representations: [Representation]
    }

    var periods: [Period] = []
    var isLive: Bool
    var isProtected: Bool

    static func isManifest(_ data: Data) -> Bool { String(decoding: data.prefix(4096), as: UTF8.self).contains("<MPD") }

    init(_ data: Data, base: URL) throws(MediaProblem) {
        guard let root = ElementReader.read(data), root.name == "MPD" else { throw .unsupported }
        isLive = root["type"] == "dynamic"
        isProtected = root.contains("ContentProtection")

        let total = Self.seconds(root["mediaPresentationDuration"])
        let elements = root.all("Period")
        let base = try Self.base(root, base)
        var start = 0.0
        for (index, element) in elements.enumerated() {
            // Parts kept in another file would need more requests; nobody but advertisement systems uses them.
            if element.attributes.keys.contains(where: { $0.hasSuffix("href") }) { throw .unsupported }
            start = Self.seconds(element["start"]) ?? start
            var duration = Self.seconds(element["duration"])
            if duration == nil {
                let next = index + 1 < elements.count ? Self.seconds(elements[index + 1]["start"]) : total
                duration = next.map { $0 - start }
            }
            // `start` grows with every period, and the numbers of the pieces are made from both.
            guard start < 1e8, duration ?? 0 >= 0 else { throw .unsupported }
            periods.append(Period(start: start, duration: duration,
                                  representations: try Self.representations(in: element, base: try Self.base(element, base))))
            start += duration ?? 0
        }
        guard periods.contains(where: { !$0.representations.isEmpty }) else { throw .unsupported }
    }

    var duration: Double? {
        periods.reduce(0.0) { sum, period in sum.flatMap { total in period.duration.map { total + $0 } } }
    }
    var isAudio: Bool { !periods.contains { $0.representations.contains { $0.kind == .video } } }

    func check() throws(MediaProblem) {
        if isProtected { throw .protected }
        if isLive { throw .live }
    }

    /// Best first. MP4 is preferred: macOS cannot play WebM.
    var videos: [Representation] {
        preferred(.video).sorted { ($0.height ?? 0, $0.bitrate ?? 0) > ($1.height ?? 0, $1.bitrate ?? 0) }
    }
    /// The qualities of the main sound track, best first.
    var audios: [Representation] {
        let all = preferred(.audio)
        let set = (all.first(where: \.isMain) ?? all.first)?.set
        return all.filter { $0.set == set }.sorted { ($0.bitrate ?? 0) > ($1.bitrate ?? 0) }
    }

    private func preferred(_ kind: MediaTrack.Kind) -> [Representation] {
        let all = periods.first?.representations.filter { $0.kind == kind } ?? []
        let mp4 = all.filter { $0.type == "mp4" }
        return mp4.isEmpty ? all : mp4
    }

    /// The pieces of one representation, over all periods.
    func track(_ kind: MediaTrack.Kind, id: String) throws(MediaProblem) -> MediaTrack {
        guard let first = periods.first?.representations.first(where: { $0.kind == kind && $0.id == id }) else { throw .unsupported }
        var track = MediaTrack(kind: kind, type: first.type, pieces: [])
        for (index, period) in periods.enumerated() {
            let same = period.representations.filter { $0.kind == kind && $0.type == first.type && $0.codecs == first.codecs }
            guard let match = same.first(where: { $0.id == id }) ?? same.first(where: { $0.height == first.height }) else {
                throw .unsupported
            }
            track.pieces += try Self.pieces(of: match, in: period, section: index)
            guard Double(track.pieces.count) < Self.maximumPieces else { throw .unsupported }
        }
        // Complete files and WebM cannot simply be written one after another.
        if periods.count > 1, track.type == "webm" || track.pieces.contains(where: \.isWholeFile) { throw .unsupported }
        return track
    }
}

// MARK: - Reading representations

extension DASHManifest {
    private static func representations(in period: Element, base: URL) throws(MediaProblem) -> [Representation] {
        var result: [Representation] = []
        for (index, set) in period.all("AdaptationSet").enumerated() {
            // Fast-forward pictures, not a video to keep.
            if set.children.contains(where: { $0["schemeIdUri"]?.contains("trickmode") ?? false }) { continue }
            let setBase = try Self.base(set, base)
            let roles = set.all("Role").compactMap { $0["value"] }
            for element in set.all("Representation") {
                let mime = element["mimeType"] ?? set["mimeType"] ?? ""
                guard let kind = MediaTrack.Kind(rawValue: set["contentType"] ?? String(mime.prefix { $0 != "/" })),
                      let id = element["id"] else { continue }
                let size = ["width", "height"].compactMap { (element[$0] ?? set[$0]).flatMap { Int($0) } }
                result.append(Representation(
                    id: id, kind: kind, type: mime.hasSuffix("webm") ? "webm" : "mp4",
                    codecs: MediaCodecs.list(element["codecs"] ?? set["codecs"]),
                    bitrate: MediaCodecs.bitrate(element["bandwidth"]), height: size.count == 2 ? size.min() : nil,
                    set: index, isMain: roles.contains("main"), chain: [period, set, element], base: try Self.base(element, setBase)))
            }
        }
        return result
    }

    private static func base(_ element: Element, _ outer: URL) throws(MediaProblem) -> URL {
        guard let text = element.first("BaseURL")?.text, !text.isEmpty else { return outer }
        return try .inPlaylist(text, base: outer)
    }

    private static func pieces(of item: Representation, in period: Period, section: Int) throws(MediaProblem) -> [MediaPiece] {
        let kinds = ["SegmentTemplate", "SegmentList", "SegmentBase"]
        guard let kind = item.chain.reversed().lazy.compactMap({ element in kinds.first { element.first($0) != nil } }).first,
              kind != "SegmentBase" else {
            // One file with everything in it, header included.
            return [MediaPiece(url: item.base, start: period.start, duration: period.duration ?? 0,
                               section: section, isWholeFile: true)]
        }
        // Innermost first. A missing value is taken from the level above.
        let levels = item.chain.reversed().compactMap { $0.first(kind) }
        func value(_ name: String) -> String? { levels.lazy.compactMap { $0[name] }.first }
        // The limits keep a hostile file from overflowing the sums below.
        func number(_ name: String, below limit: Int64 = 1 << 60) -> Int64? {
            value(name).flatMap { Int64($0) }.flatMap { (0..<limit).contains($0) ? $0 : nil }
        }
        func child(_ name: String) -> Element? { levels.lazy.compactMap { $0.first(name) }.first }

        let scale = Double(max(1, number("timescale", below: 1 << 32) ?? 1))
        let offset = number("presentationTimeOffset") ?? 0
        let firstNumber = number("startNumber") ?? 1
        let list = levels.first { $0.first("SegmentURL") != nil }?.all("SegmentURL") ?? []

        // When each piece starts and how long it lasts, in timescale units.
        var times: [(start: Int64, duration: Int64)] = []
        if let timeline = child("SegmentTimeline") {
            times = try Self.times(timeline, end: period.duration.map { Int64($0 * scale) + offset })
        } else if let duration = number("duration", below: 1 << 40), duration > 0 {
            var count = list.count
            if kind == "SegmentTemplate" {
                guard let seconds = period.duration else { throw .unsupported }
                // The total is often rounded up a little; that must not add a piece the server does not have.
                let whole = (seconds * scale / Double(duration) - 0.001).rounded(.up)
                guard whole < maximumPieces else { throw .unsupported }
                count = max(1, Int(whole))
                if let last = number("endNumber") { count = min(count, Int(clamping: last - firstNumber + 1)) }
            }
            times = (0..<max(0, count)).map { (offset + Int64($0) * duration, duration) }
        } else if !list.isEmpty {
            times = list.map { _ in (offset, 0) }
        } else {
            times = [(offset, Int64((period.duration ?? 0) * scale))]
        }

        func expand(_ template: String, _ index: Int) throws(MediaProblem) -> URL {
            let text = try Self.expand(template, id: item.id, bitrate: item.bitrate,
                                       number: firstNumber + Int64(index), time: times[index].start)
            return try .inPlaylist(text, base: item.base)
        }

        var result: [MediaPiece] = []
        if kind == "SegmentTemplate", let template = value("initialization") {
            result.append(MediaPiece(url: try expand(template, 0), start: period.start, section: section, isInit: true))
        } else if let element = child("Initialization") {
            let url = try element["sourceURL"].map { text throws(MediaProblem) in try URL.inPlaylist(text, base: item.base) } ?? item.base
            result.append(MediaPiece(url: url, range: try Self.range(element["range"]), start: period.start, section: section, isInit: true))
        }
        if kind == "SegmentList", list.count < times.count { times.removeLast(times.count - list.count) }
        for (index, time) in times.enumerated() {
            var piece = MediaPiece(url: item.base, start: period.start + Double(time.start - offset) / scale,
                                   duration: Double(time.duration) / scale, section: section)
            if kind == "SegmentTemplate" {
                guard let template = value("media") else { throw .unsupported }
                piece.url = try expand(template, index)
            } else {
                if let media = list[index]["media"] { piece.url = try .inPlaylist(media, base: item.base) }
                piece.range = try Self.range(list[index]["mediaRange"])
            }
            result.append(piece)
        }
        return result
    }

    /// Two days in pieces of one second.
    private static let maximumPieces = 200_000.0

    /// `<S t="0" d="4000" r="2"/>`: `r` more pieces of the same length follow; -1 means until the next one or the end.
    private static func times(_ timeline: Element, end: Int64?) throws(MediaProblem) -> [(start: Int64, duration: Int64)] {
        var result: [(start: Int64, duration: Int64)] = []
        var time: Int64 = 0
        let entries = timeline.all("S")
        for (index, entry) in entries.enumerated() {
            guard let duration = entry["d"].flatMap({ Int64($0) }), duration > 0, duration < 1 << 40 else { throw .unsupported }
            time = try start(of: entry) ?? time
            let more = entry["r"].flatMap { Int64($0) } ?? 0
            guard (-1..<Int64(maximumPieces)).contains(more) else { throw .unsupported }
            var count = more + 1
            if count == 0 {
                let next = index + 1 < entries.count ? try start(of: entries[index + 1]) : end
                guard let next else { throw .unsupported }
                count = (next - time + duration - 1) / duration
            }
            guard Double(count) + Double(result.count) < maximumPieces, time < 1 << 60 else { throw .unsupported }
            for _ in 0..<max(0, count) {
                result.append((time, duration))
                time += duration
            }
        }
        return result
    }

    private static func start(of entry: Element) throws(MediaProblem) -> Int64? {
        guard let time = entry["t"].flatMap({ Int64($0) }) else { return nil }
        guard (0..<1 << 60).contains(time) else { throw .unsupported }
        return time
    }

    /// `$Number%05d$` and friends; `$$` is a dollar sign.
    static func expand(_ template: String, id: String, bitrate: Int?, number: Int64, time: Int64) throws(MediaProblem) -> String {
        let parts = template.components(separatedBy: "$")
        guard parts.count % 2 == 1 else { throw .unsupported }
        var result = ""
        for (index, part) in parts.enumerated() {
            if index % 2 == 0 { result += part; continue }
            let pieces = part.components(separatedBy: "%0")
            let value: String
            switch pieces[0] {
            case "": value = "$"
            case "RepresentationID": value = id
            case "Bandwidth": value = String(bitrate ?? 0)
            case "Number": value = String(number)
            case "Time": value = String(time)
            default: throw .unsupported
            }
            let width = pieces.count > 1 ? Int(pieces[1].dropLast()) ?? 0 : 0
            result += String(repeating: "0", count: max(0, min(32, max(0, width)) - value.count)) + value
        }
        return result
    }

    private static func range(_ text: String?) throws(MediaProblem) -> ClosedRange<Int64>? {
        guard let text else { return nil }
        let ends = text.split(separator: "-").compactMap { Int64($0) }
        guard ends.count == 2, ends[0] >= 0, ends[0] <= ends[1], ends[1] < 1 << 42 else { throw .unsupported }
        return ends[0]...ends[1]
    }

    /// `PT1H2M3.5S`
    static func seconds(_ text: String?) -> Double? {
        guard let text, text.hasPrefix("P") else { return nil }
        var total = 0.0
        var digits = ""
        var isTime = false
        for character in text.dropFirst() {
            if character.isNumber || character == "." { digits.append(character); continue }
            if character == "T" { isTime = true; continue }
            guard let value = Double(digits) else { return nil }
            digits = ""
            switch character {
            case "D": total += value * 86_400
            case "H": total += value * 3600
            case "M" where isTime: total += value * 60
            case "S": total += value
            default: return nil
            }
        }
        return total < 1e8 ? total : nil
    }
}

// MARK: - XML

private struct Element: Sendable {
    var name: String
    var attributes: [String: String]
    var children: [Element] = []
    var text = ""

    subscript(name: String) -> String? { attributes[name] }
    func first(_ name: String) -> Element? { children.first { $0.name == name } }
    func all(_ name: String) -> [Element] { children.filter { $0.name == name } }
    func contains(_ name: String) -> Bool { children.contains { $0.name == name || $0.contains(name) } }
}

private final class ElementReader: NSObject, XMLParserDelegate {
    private var open: [Element] = []
    private var root: Element?

    static func read(_ data: Data) -> Element? {
        let reader = ElementReader()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = reader
        return parser.parse() ? reader.root : nil
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        // Real manifests are a handful of levels deep. This keeps a hostile one from exhausting the stack.
        if open.count > 32 { parser.abortParsing(); return }
        open.append(Element(name: elementName, attributes: attributeDict))
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if !open.isEmpty { open[open.count - 1].text += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard var element = open.popLast() else { return }
        element.text = element.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if open.isEmpty { root = element } else { open[open.count - 1].children.append(element) }
    }
}
