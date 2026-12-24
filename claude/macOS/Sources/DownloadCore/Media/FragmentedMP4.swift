import Foundation

/// Reads and moves the timestamps of MP4 fragments.
///
/// After a discontinuity or in a new DASH period, timestamps may start again. Written one after another into one file,
/// such pieces would play on top of each other, so later ones are moved to where they belong.
enum FragmentedMP4 {
    struct Track: Hashable, Sendable {
        var isVideo: Bool
        var timescale: UInt32
        /// "avc1", "mp4a"
        var format: String
        /// The decoder settings of H.264 and H.265. Pieces that differ here cannot share one header.
        var configuration: Data?
        var width: Int?
        var height: Int?
    }

    /// The tracks in a header (`moov`), by their number.
    static func tracks(in header: Data) -> [UInt32: Track] {
        var result: [UInt32: Track] = [:]
        for trak in find(["moov", "trak"], in: header) {
            guard let tkhd = find(["tkhd"], in: header, trak).first, let mdhd = find(["mdia", "mdhd"], in: header, trak).first,
                  let hdlr = find(["mdia", "hdlr"], in: header, trak).first,
                  let stsd = find(["mdia", "minf", "stbl", "stsd"], in: header, trak).first,
                  let number = header.uint32(tkhd.lowerBound + (header.isLong(tkhd) ? 20 : 12), in: tkhd),
                  let timescale = header.uint32(mdhd.lowerBound + (header.isLong(mdhd) ? 20 : 12), in: mdhd), timescale > 0,
                  let entry = boxes(in: header, stsd.dropFirst(8)).first else { continue }
            let handler = header.text(hdlr.lowerBound + 8, in: hdlr)
            guard handler == "vide" || handler == "soun" else { continue }
            var track = Track(isVideo: handler == "vide", timescale: timescale, format: entry.type)
            if track.isVideo {
                // Box contents of a picture format: 24 bytes, width, height, more up to 78, then further boxes.
                if let size = header.uint32(entry.body.lowerBound + 24, in: entry.body) {
                    track.width = Int(size >> 16)
                    track.height = Int(size & 0xFFFF)
                }
                track.configuration = boxes(in: header, entry.body.dropFirst(78))
                    .first { $0.type == "avcC" || $0.type == "hvcC" }.map { Data(header[$0.body]) }
            }
            result[number] = track
        }
        return result
    }

    /// Seconds at which the first fragment starts, or nil when it does not say.
    static func firstTime(in piece: Data, tracks: [UInt32: Track]) -> Double? {
        times(in: piece, tracks: tracks).first.map { Double($0.value) / Double($0.timescale) }
    }

    /// Adds `seconds` to every timestamp.
    static func move(_ piece: inout Data, by seconds: Double, tracks: [UInt32: Track]) throws(MediaProblem) {
        for time in times(in: piece, tracks: tracks) {
            let moved = (Double(time.value) + seconds * Double(time.timescale)).rounded()
            guard moved < (time.size == 8 ? 0x1p62 : 0x1p32) else { throw .unsupported }
            let value = UInt64(max(0, moved))
            for index in 0..<time.size {
                piece[time.position + index] = UInt8(truncatingIfNeeded: value >> (8 * UInt64(time.size - 1 - index)))
            }
        }
        // An index would still name the old times. Players do not need it.
        for box in boxes(in: piece, piece.startIndex..<piece.endIndex) where box.type == "sidx" {
            piece.replaceSubrange(box.body.lowerBound - 4..<box.body.lowerBound, with: Data("free".utf8))
        }
    }

    private struct Time { var position: Int; var size: Int; var value: UInt64; var timescale: UInt32 }

    private static func times(in piece: Data, tracks: [UInt32: Track]) -> [Time] {
        find(["moof", "traf"], in: piece).compactMap { traf in
            guard let tfhd = find(["tfhd"], in: piece, traf).first, let tfdt = find(["tfdt"], in: piece, traf).first,
                  let number = piece.uint32(tfhd.lowerBound + 4, in: tfhd), let track = tracks[number] else { return nil }
            let position = tfdt.lowerBound + 4
            guard let first = piece.uint32(position, in: tfdt) else { return nil }
            guard piece.isLong(tfdt) else {
                return Time(position: position, size: 4, value: UInt64(first), timescale: track.timescale)
            }
            guard let second = piece.uint32(position + 4, in: tfdt) else { return nil }
            return Time(position: position, size: 8, value: UInt64(first) << 32 | UInt64(second), timescale: track.timescale)
        }
    }

    /// Contents of all boxes at a path such as `moov`, `trak`.
    private static func find(_ path: [String], in data: Data, _ range: Range<Int>? = nil) -> [Range<Int>] {
        path.reduce([range ?? data.startIndex..<data.endIndex]) { ranges, type in
            ranges.flatMap { boxes(in: data, $0) }.filter { $0.type == type }.map(\.body)
        }
    }

    private static func boxes(in data: Data, _ range: Range<Int>) -> [(type: String, body: Range<Int>)] {
        var result: [(type: String, body: Range<Int>)] = []
        var position = range.lowerBound
        while let short = data.uint32(position, in: range), let type = data.text(position + 4, in: range) {
            var head = 8
            var size = Int(short)
            if short == 0 { size = range.upperBound - position }
            if short == 1 {
                guard let high = data.uint32(position + 8, in: range), let low = data.uint32(position + 12, in: range),
                      high < 1 << 30 else { break }
                size = Int(high) << 32 | Int(low)
                head = 16
            }
            guard size >= head, size <= range.upperBound - position else { break }
            result.append((type, position + head..<position + size))
            position += size
        }
        return result
    }
}

private extension Data {
    func uint32(_ position: Int, in range: Range<Int>) -> UInt32? {
        guard position >= range.lowerBound, position + 4 <= range.upperBound else { return nil }
        return self[position..<position + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    func text(_ position: Int, in range: Range<Int>) -> String? {
        guard position >= range.lowerBound, position + 4 <= range.upperBound else { return nil }
        return String(decoding: self[position..<position + 4], as: UTF8.self)
    }

    /// Version 1 of a box has 64-bit times.
    func isLong(_ box: Range<Int>) -> Bool { !box.isEmpty && self[box.lowerBound] == 1 }
}
