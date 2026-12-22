import Foundation

/// What a URL or a name says about a file before the server has been asked.
enum LocalNames {
    /// The last part of the URL's path. "index.html" when there is none.
    static func name(from url: URL) -> String {
        let path = url.path(percentEncoded: true)
        return path.isEmpty || path.hasSuffix("/") ? "index.html" : FileNames.sanitise(url.lastPathComponent)
    }

    /// Lowercase, without the dot. "gz" for "a.tar.gz".
    static func fileType(_ name: String) -> String { (name as NSString).pathExtension.lowercased() }
}

/// Moves finished files to their folder. One at a time, so two files never pick the same free name.
actor FileMover {
    /// Never overwrites: takes the next free name. Returns where the file is now.
    /// `makeRoom` runs when the file is on the right disk, just before it gets its name.
    func move(_ file: URL, to folder: URL, named name: String, makeRoom: @MainActor () -> Void = {}) async throws -> URL {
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
        await makeRoom()
        let target = folder.appendingPathComponent(FileNames.unique(name, in: folder))
        try files.moveItem(at: file, to: target)
        return target
    }

    static func volume(of url: URL) -> Int? {
        try? FileManager.default.attributesOfItem(atPath: url.path)[.systemNumber] as? Int
    }
}

extension URL {
    var isWeb: Bool { ["http", "https"].contains(scheme?.lowercased()) && host?.isEmpty == false }

    var portInUse: Int? { port ?? (scheme?.lowercased() == "https" ? 443 : scheme?.lowercased() == "http" ? 80 : nil) }

    /// The same protocol, server and port.
    func isSameSite(as other: URL) -> Bool {
        scheme?.lowercased() == other.scheme?.lowercased() && host?.lowercased() == other.host?.lowercased() && portInUse == other.portInUse
    }

    /// Takes "user:password@" out of the URL, so the password is never saved with it.
    var separatingLogin: (url: URL, login: Credential?) {
        guard user != nil || password != nil, var parts = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return (self, nil) }
        let login = Credential(userName: parts.user ?? "", password: parts.password ?? "")
        parts.user = nil
        parts.password = nil
        return (parts.url ?? self, login)
    }
}
