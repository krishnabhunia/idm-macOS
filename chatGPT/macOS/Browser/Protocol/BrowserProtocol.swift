import Foundation
#if os(macOS)
import Darwin
import Security
#else
import Glibc
#endif

/// Browsers can invoke the native executable directly, bypassing Launch Services.
public enum IDMRuntime {
    public static func supports(macOS version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Bool {
        version.majorVersion >= 27
    }
}

/// The extension only sends links. Browser cookies, authentication headers, and
/// the user's download path are deliberately absent from the wire format.
public struct WebFile: Codable, Sendable {
    public let url: URL
    public let filename: String?
    public let size: Int64?
    public let format: String?
    public let quality: String?

    var valid: Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased()),
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.fragment == nil,
              url.absoluteString.utf8.count <= 8192,
              (size ?? 0) >= 0 else { return false }
        for value in [filename, format, quality].compactMap({$0}) {
            if value.utf8.count > 512 || value.rangeOfCharacter(from: .controlCharacters) != nil {
                return false
            }
        }
        if let filename, filename == "." || filename == ".." ||
            filename.contains("/") || filename.contains("\\") || filename.contains(":") {
            return false
        }
        let sensitive = ["password", "passwd", "token", "access_token", "refresh_token", "api_key", "apikey",
                         "authorization", "auth", "cookie", "sessionid"]
        return !(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .contains(where: { sensitive.contains($0.name.lowercased()) })
    }
}

public struct BrowserMessage: Codable, Sendable {
    public static let maximumSize = 128 * 1024
    public static let browsers = ["Chrome", "Edge", "Firefox", "Safari"]
    public let browser: String
    public let action: String
    public let files: [WebFile]

    public var valid: Bool {
        Self.browsers.contains(browser)
            && ((action == "download" && files.count == 1) ||
                (action == "media" && (1...50).contains(files.count)))
            && files.allSatisfy(\.valid)
    }

    public static func decode(_ data: Data) throws -> BrowserMessage {
        guard data.count <= maximumSize else { throw CocoaError(.fileReadTooLarge) }
        let message = try JSONDecoder().decode(Self.self, from: data)
        guard message.valid else { throw CocoaError(.fileReadCorruptFile) }
        return message
    }
}

/// Hold an advisory lock for the lifetime of the native message. A killed
/// helper cannot leave a live prompt after the browser resumes its transfer.
private final class RequestLease: @unchecked Sendable {
    private let descriptor: Int32

    init(_ file: URL) throws {
        let fd = open(file.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            _ = close(fd)
            throw CocoaError(.fileWriteNoPermission)
        }
        descriptor = fd
    }

    deinit { _ = close(descriptor) }

    static func hasHolder(_ file: URL) -> Bool {
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { _ = close(fd) }
        return flock(fd, LOCK_SH | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }
}

public struct Incoming: Sendable {
    public let message: BrowserMessage
    public let id: UUID
    fileprivate let directory: URL
    fileprivate let expires: Date
    fileprivate let lease: RequestLease?
    fileprivate func path(_ state: String) -> URL {
        directory.appendingPathComponent(id.uuidString + "." + state)
    }

    public var isPending: Bool {
        guard expires > Date() else { return false }
        if lease != nil { return FileManager.default.fileExists(atPath: path("pending").path) }
        return RequestLease.hasHolder(path("pending"))
    }

    /// The first process to rename the pending file wins. This also resolves
    /// simultaneous timeout and acceptance without falling back twice.
    @discardableResult
    public func resolve(accepted: Bool) -> Bool {
        guard !accepted || isPending else { return false }
        return rename(path("pending").path, path(accepted ? "accepted" : "declined").path) == 0
    }

    public func wait() -> Bool {
        while isPending { Thread.sleep(forTimeInterval: 0.10) }
        resolve(accepted: false)
        let ok = unlink(path("accepted").path) == 0
        _ = unlink(path("declined").path)
        return ok
    }
}

public struct BrowserMailbox: Sendable {
    private let directory: URL
    private let safari: Bool
    private let lifetime: TimeInterval = 120

    private static func secureFolder(_ url: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let a = try manager.attributesOfItem(atPath: url.path)
        guard a[.type] as? FileAttributeType == .typeDirectory,
              (a[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
            throw CocoaError(.fileWriteNoPermission)
        }
        if (a[.posixPermissions] as? NSNumber)?.intValue != 0o700 {
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
    }

    public init(root: URL, safari: Bool) throws {
        self.safari = safari
        let app = root.appendingPathComponent("IDM", isDirectory: true)
        try Self.secureFolder(app)
        directory = app.appendingPathComponent("BrowserInbox", isDirectory: true)
        try Self.secureFolder(directory)
    }

    public static func local() throws -> BrowserMailbox {
        let support = try FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
        return try BrowserMailbox(root: support, safari: false)
    }

    #if os(macOS)
    public static func sharedSafari() -> BrowserMailbox? {
        guard let task = SecTaskCreateFromSelf(nil),
              let groups = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil) as? [String],
              let group = groups.first(where: { $0.hasSuffix(".com.krishnabhunia.idm.shared") }),
              let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { return nil }
        return try? BrowserMailbox(root: root, safari: true)
    }
    #endif

    /// An opt-in flag lets disabled browsers bypass the app even when it is
    /// closed. The sandboxed Safari handler also requires a live heartbeat.
    public func announce(enabled: (String) -> Bool) {
        for name in BrowserMessage.browsers where (name == "Safari") == safari {
            let flag = directory.appendingPathComponent(name + ".enabled")
            if enabled(name) {
                if safari || !FileManager.default.fileExists(atPath: flag.path) {
                    try? Data().write(to: flag, options: .atomic)
                }
            } else {
                _ = unlink(flag.path)
            }
        }
    }

    /// Safari cannot launch a closed app. Remove its heartbeat immediately,
    /// but keep desktop host preferences for the next launch.
    public func endSession() {
        if safari { announce { _ in false } }
        for incoming in pending(excluding: []) { incoming.resolve(accepted: false) }
    }

    public func submit(_ message: BrowserMessage) throws -> Incoming {
        guard message.valid, (message.browser == "Safari") == safari else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let flag = directory.appendingPathComponent(message.browser + ".enabled")
        let stamp = try flag.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        guard let stamp, !safari || stamp.timeIntervalSinceNow > -6 else {
            throw CocoaError(.fileReadNoPermission)
        }
        let id = UUID()
        let staging = directory.appendingPathComponent(id.uuidString + ".staging")
        let bytes = try JSONEncoder().encode(message)
        guard bytes.count <= BrowserMessage.maximumSize else { throw CocoaError(.fileReadTooLarge) }
        try bytes.write(to: staging, options: .withoutOverwriting)
        defer { _ = unlink(staging.path) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.path)
        let request = try Incoming(message: message, id: id, directory: directory,
            expires: Date().addingTimeInterval(lifetime), lease: RequestLease(staging))
        // Atomic publication without overwriting any other request.
        try FileManager.default.linkItem(at: staging, to: request.path("pending"))
        return request
    }

    public func pending(excluding seen: Set<UUID>) -> [Incoming] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        var found = [Incoming]()
        for file in files {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  !seen.contains(id),
                  let values = try? file.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let stamp = values.contentModificationDate else { continue }
            if stamp.timeIntervalSinceNow < -lifetime - 30 {
                _ = unlink(file.path)
                continue
            }
            guard file.pathExtension == "pending",
                  (values.fileSize ?? Int.max) <= BrowserMessage.maximumSize,
                  let bytes = try? Data(contentsOf: file),
                  let message = try? BrowserMessage.decode(bytes),
                  (message.browser == "Safari") == safari else { continue }
            let request = Incoming(message: message, id: id, directory: directory,
                expires: stamp.addingTimeInterval(lifetime), lease: nil)
            if request.isPending { found.append(request) }
        }
        return found.sorted { $0.expires < $1.expires }
    }
}
