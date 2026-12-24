import Foundation

/// Safe and free names for files.
public enum FileNames {
    /// APFS allows 255 bytes for one name.
    private static let longest = 255

    /// The name the server suggests, else the end of the URL, else nil.
    public static func suggested(disposition: String?, url: URL, mimeType: String? = nil) -> String? {
        let raw = disposition.flatMap(name(fromDisposition:)) ?? name(of: url)
        guard var name = raw, !name.isEmpty else { return nil }
        if !hasExtension(name), let type = mimeType.flatMap({ extensions[$0.lowercased()] }) { name += "." + type }
        return sanitise(name)
    }

    /// Makes any text usable as a file name. Keeps the extension when the name is too long.
    public static func sanitise(_ name: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in name.unicodeScalars {
            switch scalar {
            case "/", "\\", ":": scalars.append("_")
            // Characters that change the reading direction can hide the real extension.
            case "\u{200E}", "\u{200F}", "\u{202A}"..."\u{202E}", "\u{2066}"..."\u{2069}", "\u{2028}", "\u{2029}": break
            case _ where scalar.properties.generalCategory == .control: break
            default: scalars.append(scalar)
            }
        }
        let trimmed = String(scalars).trimmingCharacters(in: .whitespaces).drop { $0 == "." || $0 == " " }
        return trimmed.isEmpty ? "download" : shorten(String(trimmed), to: longest)
    }

    /// `name`, or "name (2).ext" and so on when the folder or `taken` already has it. Upper and lower case count as the same.
    public static func unique(_ name: String, in folder: URL, taken: Set<String> = []) -> String {
        let taken = Set(taken.map { $0.lowercased() })
        var candidate = name
        var number = 2
        while taken.contains(candidate.lowercased())
            || FileManager.default.fileExists(atPath: folder.appendingPathComponent(candidate).path) {
            let (stem, type) = split(name)
            let ending = " (\(number))" + type
            candidate = shorten(stem, to: longest - ending.utf8.count) + ending
            number += 1
        }
        return candidate
    }

    // MARK: Parts of a name

    /// The extension keeps its dot. "a.tar.gz" becomes "a" and ".tar.gz".
    private static func split(_ name: String) -> (stem: String, type: String) {
        guard hasExtension(name), let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        if name[..<dot].lowercased().hasSuffix(".tar"), dot > name.index(name.startIndex, offsetBy: 4) {
            let start = name.index(dot, offsetBy: -4)
            return (String(name[..<start]), String(name[start...]))
        }
        return (String(name[..<dot]), String(name[dot...]))
    }

    /// "Report v1.2" has none.
    private static func hasExtension(_ name: String) -> Bool {
        let type = (name as NSString).pathExtension
        return (1...10).contains(type.count) && type.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
            && type.contains { $0.isLetter }
    }

    private static func shorten(_ name: String, to limit: Int) -> String {
        guard name.utf8.count > limit else { return name }
        var (stem, type) = split(name)
        while stem.utf8.count + type.utf8.count > limit, !stem.isEmpty { stem.removeLast() }
        return stem + type
    }

    private static func name(of url: URL) -> String? {
        let last = url.lastPathComponent
        return last == "/" ? nil : last
    }

    // MARK: Content-Disposition

    static func name(fromDisposition header: String) -> String? {
        let parameters = parameters(of: repaired(header))
        if let extended = parameters["filename*"], let name = decoded(extended) { return lastPart(name) }
        return parameters["filename"].map(lastPart)
    }

    /// Some servers send a whole path.
    private static func lastPart(_ name: String) -> String {
        name.split { $0 == "/" || $0 == "\\" }.last.map(String.init) ?? ""
    }

    /// Header bytes outside ASCII arrive as Latin-1, but most servers mean UTF-8.
    private static func repaired(_ header: String) -> String {
        guard let bytes = header.data(using: .isoLatin1) else { return header }
        return String(data: bytes, encoding: .utf8) ?? header
    }

    private static func parameters(of header: String) -> [String: String] {
        var result: [String: String] = [:]
        var rest = header.drop { $0 != ";" }
        while rest.popFirst() != nil {
            let key = rest.prefix { $0 != "=" && $0 != ";" }
            rest = rest.dropFirst(key.count)
            guard rest.first == "=" else { continue }
            rest = rest.dropFirst().drop { $0 == " " }
            var value = ""
            if rest.first == "\"" {
                rest.removeFirst()
                while let character = rest.popFirst(), character != "\"" {
                    if character == "\\", let next = rest.first, next == "\"" || next == "\\" {
                        value.append(rest.removeFirst())
                    } else {
                        value.append(character)
                    }
                }
                rest = rest.drop { $0 != ";" }
            } else {
                value = rest.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces)
                rest = rest.drop { $0 != ";" }
            }
            result[key.trimmingCharacters(in: .whitespaces).lowercased()] = value
        }
        return result
    }

    /// RFC 8187: `UTF-8'en'na%C3%AFve.txt`
    private static func decoded(_ value: String) -> String? {
        let parts = value.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let encoding: String.Encoding
        switch parts[0].lowercased() {
        case "utf-8": encoding = .utf8
        case "iso-8859-1": encoding = .isoLatin1
        default: return nil
        }
        var bytes = Data()
        var rest = Substring(parts[2]).utf8
        while let byte = rest.popFirst() {
            if byte == UInt8(ascii: "%") {
                guard let code = UInt8(String(decoding: rest.prefix(2), as: UTF8.self), radix: 16) else { return nil }
                bytes.append(code)
                rest = rest.dropFirst(2)
            } else {
                bytes.append(byte)
            }
        }
        return String(data: bytes, encoding: encoding).flatMap { $0.isEmpty ? nil : $0 }
    }

    private static let extensions = [
        "application/epub+zip": "epub", "application/gzip": "gz", "application/java-archive": "jar", "application/json": "json",
        "application/msword": "doc", "application/pdf": "pdf", "application/rtf": "rtf", "application/vnd.ms-excel": "xls",
        "application/vnd.ms-powerpoint": "ppt",
        "application/vnd.openxmlformats-officedocument.presentationml.presentation": "pptx",
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": "xlsx",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document": "docx",
        "application/vnd.rar": "rar", "application/x-7z-compressed": "7z", "application/x-apple-diskimage": "dmg",
        "application/x-bzip2": "bz2", "application/x-gzip": "gz", "application/x-iso9660-image": "iso",
        "application/x-rar-compressed": "rar", "application/x-tar": "tar", "application/x-xz": "xz", "application/xml": "xml",
        "application/x-zip-compressed": "zip", "application/zip": "zip", "audio/aac": "aac", "audio/flac": "flac",
        "audio/mp4": "m4a", "audio/mpeg": "mp3", "audio/ogg": "ogg", "audio/wav": "wav", "audio/x-m4a": "m4a", "audio/x-wav": "wav",
        "image/gif": "gif", "image/jpeg": "jpg", "image/png": "png", "image/svg+xml": "svg", "image/tiff": "tif", "image/webp": "webp",
        "text/csv": "csv", "text/html": "html", "text/plain": "txt", "text/xml": "xml",
        "video/mp2t": "ts", "video/mp4": "mp4", "video/quicktime": "mov", "video/webm": "webm", "video/x-matroska": "mkv",
    ]
}
