import Foundation

/// Passwords. Keychain on macOS; tests use `MemoryCredentialStore`.
public protocol CredentialStore: Sendable {
    func password(for id: UUID) throws -> String?
    func setPassword(_ password: String?, for id: UUID) throws
}

/// Things only macOS can do. The app provides them; tests use a recorder.
@MainActor
public protocol SystemServices: AnyObject, Sendable {
    /// Holds off idle sleep while true. Closing the lid still sleeps the Mac.
    func setKeepsAwake(_ awake: Bool)
    func sleepNow() throws
    func shutDown() throws
    func quit()
    /// Marks the file as downloaded from the internet, so macOS checks it when it is opened.
    func markAsDownloaded(_ file: URL, from source: URL, page: URL?)
    func moveToTrash(_ file: URL) throws
    func open(_ file: URL)
    func freeSpace(at folder: URL) -> Int64?
}

public final class MemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var passwords: [UUID: String] = [:]
    public init() {}
    public func password(for id: UUID) throws -> String? { lock.withLock { passwords[id] } }
    public func setPassword(_ password: String?, for id: UUID) throws { lock.withLock { passwords[id] = password } }
}
