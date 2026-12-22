import Foundation

/// File names for new downloads.
enum LocalNames {
    /// The last part of the URL's path. "index.html" when there is none.
    static func name(from url: URL) -> String {
        let path = url.path(percentEncoded: true)
        return path.isEmpty || path.hasSuffix("/") ? "index.html" : safe(url.lastPathComponent)
    }

    /// Without characters that change the folder or hide the file, and short enough for every file system.
    static func safe(_ name: String) -> String {
        var name = String(name.map { character in
            character == "/" || character == ":" || character == "\\" ||
                character.unicodeScalars.contains { $0.properties.generalCategory == .control } ? "-" : character
        })
        name = name.trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        guard !name.isEmpty else { return "download" }
        var (stem, suffix) = split(name)
        while stem.utf8.count + suffix.utf8.count > 220, stem.count > 1 { stem.removeLast() }
        return stem + suffix
    }

    /// `name`, or "name (2).ext" and so on when `isTaken` says it is in use.
    static func unique(_ name: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }
        let (stem, suffix) = split(name)
        var number = 2
        while isTaken("\(stem) (\(number))\(suffix)") { number += 1 }
        return "\(stem) (\(number))\(suffix)"
    }

    static func exists(_ name: String, in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }

    /// Lowercase, without the dot. "gz" for "a.tar.gz".
    static func fileType(_ name: String) -> String { (name as NSString).pathExtension.lowercased() }

    /// Keeps ".tar.gz" together.
    private static func split(_ name: String) -> (stem: String, suffix: String) {
        let type = (name as NSString).pathExtension
        guard !type.isEmpty, type.count <= 10 else { return (name, "") }
        let stem = String(name.dropLast(type.count + 1))
        guard stem.lowercased().hasSuffix(".tar"), stem.count > 4 else { return (stem, "." + type) }
        return (String(stem.dropLast(4)), stem.suffix(4) + "." + type)
    }
}

/// Moves finished files to their folder. One at a time, so two files never pick the same free name.
actor FileMover {
    /// Never overwrites: takes the next free name. Returns where the file is now.
    func move(_ file: URL, to folder: URL, named name: String) async throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        var file = file
        if Self.volume(of: file) != Self.volume(of: folder) {
            // Copied under a hidden name first, so an unfinished file never shows up in the folder.
            let (source, copy) = (file, folder.appendingPathComponent("." + file.lastPathComponent))
            try await Task.detached {
                try? FileManager.default.removeItem(at: copy)
                do { try FileManager.default.copyItem(at: source, to: copy) } catch {
                    try? FileManager.default.removeItem(at: copy)
                    throw error
                }
                try? FileManager.default.removeItem(at: source)
            }.value
            file = copy
        }
        let target = folder.appendingPathComponent(LocalNames.unique(name) { LocalNames.exists($0, in: folder) })
        try files.moveItem(at: file, to: target)
        return target
    }

    static func volume(of url: URL) -> Int? {
        try? FileManager.default.attributesOfItem(atPath: url.path)[.systemNumber] as? Int
    }
}

extension URL {
    var isWeb: Bool { ["http", "https"].contains(scheme?.lowercased()) && host?.isEmpty == false }

    /// Takes "user:password@" out of the URL, so the password is never saved with it.
    var separatingLogin: (url: URL, login: Credential?) {
        guard user != nil || password != nil, var parts = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return (self, nil) }
        let login = Credential(userName: parts.user ?? "", password: parts.password ?? "")
        parts.user = nil
        parts.password = nil
        return (parts.url ?? self, login)
    }
}
