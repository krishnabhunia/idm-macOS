import Foundation

public enum BridgeError: Error, Hashable {
    /// Socket paths are limited to about 100 bytes.
    case pathTooLong
    /// Another running copy of the app answers on this socket.
    case alreadyRunning
    case system(call: String, code: Int32)
}

/// The few POSIX calls the helper, the app and the test-file server need.
enum UnixSocket {
    static func connect(to url: URL) throws -> Int32 {
        let fd = try open(AF_UNIX)
        guard try withAddress(url, { cConnect(fd, $0, $1) }) == 0 else {
            let code = errno
            close(fd)
            throw BridgeError.system(call: "connect", code: code)
        }
        return fd
    }

    /// Listens on `url` for this user only. A socket left behind by a crash is replaced.
    static func listen(at url: URL) throws -> Int32 {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        if let other = try? connect(to: url) {
            close(other)
            throw BridgeError.alreadyRunning
        }
        var info = stat()
        if lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK { unlink(url.path) }
        let fd = try open(AF_UNIX)
        // The mode is set before `listen`, so nobody can connect while it is still open to others.
        guard try withAddress(url, { bind(fd, $0, $1) }) == 0, chmod(url.path, 0o600) == 0, cListen(fd, 8) == 0 else {
            let code = errno
            close(fd)
            throw BridgeError.system(call: "listen", code: code)
        }
        setNonBlocking(fd)
        return fd
    }

    static func open(_ family: Int32) throws -> Int32 {
        #if canImport(Darwin)
        let fd = socket(family, SOCK_STREAM, 0)
        #else
        let fd = socket(family, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        guard fd >= 0 else { throw BridgeError.system(call: "socket", code: errno) }
        prepare(fd)
        return fd
    }

    /// Not inherited by programs the app starts; a write to a closed connection returns an error instead of ending the app.
    static func prepare(_ fd: Int32) {
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        #if canImport(Darwin)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    static func setNonBlocking(_ fd: Int32) { _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) }

    static func peerIsThisUser(_ fd: Int32) -> Bool {
        #if canImport(Darwin)
        var user = uid_t()
        var group = gid_t()
        return getpeereid(fd, &user, &group) == 0 && user == getuid()
        #else
        // `struct ucred { pid, uid, gid }`, which Glibc does not show to Swift.
        var credentials: (pid: Int32, uid: UInt32, gid: UInt32) = (0, 0, 0)
        var size = socklen_t(MemoryLayout.size(ofValue: credentials))
        return getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &credentials, &size) == 0 && credentials.uid == getuid()
        #endif
    }

    /// Nil at the end or after an error. Empty when nothing has arrived yet.
    static func receive(_ fd: Int32) -> Data? {
        var bytes = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = read(fd, &bytes, bytes.count)
            if count > 0 { return Data(bytes[..<count]) }
            if count == 0 { return nil }
            if errno == EINTR { continue }
            return errno == EAGAIN || errno == EWOULDBLOCK ? Data() : nil
        }
    }

    /// Sends all of it. False when the other side is gone or takes nothing for 2 seconds.
    static func send(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                #if canImport(Darwin)
                let count = cSend(fd, bytes.baseAddress! + sent, bytes.count - sent, 0)
                #else
                let count = cSend(fd, bytes.baseAddress! + sent, bytes.count - sent, Int32(MSG_NOSIGNAL))
                #endif
                if count > 0 { sent += count; continue }
                if count < 0 && errno == EINTR { continue }
                guard count < 0, errno == EAGAIN || errno == EWOULDBLOCK, isReady(fd, for: POLLOUT, milliseconds: 2000) else { return false }
            }
            return true
        }
    }

    static func isReady(_ fd: Int32, for events: Int32, milliseconds: Int32) -> Bool {
        var entry = pollfd(fd: fd, events: Int16(events), revents: 0)
        return poll(&entry, 1, milliseconds) > 0
    }

    private static func withAddress<R>(_ url: URL, _ body: (UnsafePointer<sockaddr>, socklen_t) -> R) throws -> R {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(url.path.utf8)
        // One byte stays free for the ending zero.
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else { throw BridgeError.pathTooLong }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
}

// The C functions, under names the ones above do not hide.
private func cConnect(_ fd: Int32, _ address: UnsafePointer<sockaddr>, _ size: socklen_t) -> Int32 { connect(fd, address, size) }
private func cListen(_ fd: Int32, _ waiting: Int32) -> Int32 { listen(fd, waiting) }
private func cSend(_ fd: Int32, _ bytes: UnsafeRawPointer, _ count: Int, _ flags: Int32) -> Int { send(fd, bytes, count, flags) }
