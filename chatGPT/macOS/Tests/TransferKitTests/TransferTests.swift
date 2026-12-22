import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import TransferKit

private final class History: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [TransferProgress] = []

    func append(_ progress: TransferProgress) {
        lock.lock()
        entries.append(progress)
        lock.unlock()
    }

    var reports: [TransferProgress] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}

final class TransferTests: XCTestCase {
    private var server: Process!
    private var root: URL!
    private var base: URL!
    private var partials: URL { root.appendingPathComponent("partial") }
    private var file: URL { root.appendingPathComponent("result") }
    private var log: String { (try? String(contentsOf: root.appendingPathComponent("requests.log"))) ?? "" }
    private let size = 4 * 1024 * 1024 + 123

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/transfer_server.py")
        let portPipe = Pipe()
        server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        server.arguments = ["python3", "-u", script.path, root.path]
        server.standardOutput = portPipe
        try server.run()
        let port = String(decoding: portPipe.fileHandleForReading.availableData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = UInt16(port) else { throw XCTSkip("The loopback fixture requires Python 3.") }
        base = URL(string: "http://127.0.0.1:\(port)/")!
    }

    override func tearDownWithError() throws {
        if server.isRunning {
            server.terminate()
            server.waitUntilExit()
        }
        try FileManager.default.removeItem(at: root)
    }

    private func transfer(_ path: String, limit: Int64? = nil, connections: Int = 8) -> HTTPTransfer {
        HTTPTransfer(request: URLRequest(url: base.appendingPathComponent(path)), destination: file,
                     partialDirectory: partials, maxConnections: connections, speedLimit: limit)
    }

    private func verifyContent() throws {
        let data = try Data(contentsOf: file)
        XCTAssertEqual(data.count, size)
        let block = Data((0...255).map(UInt8.init))
        var expected = Data(capacity: size + 256)
        while expected.count < size { expected.append(block) }
        XCTAssertEqual(data, expected.prefix(size))
        #if os(macOS)
        let flags = getxattr(file.path, "com.apple.quarantine", nil, 0, 0, 0)
        XCTAssertGreaterThan(flags, 0)
        #endif
    }

    private func pause(_ path: String) async throws -> TransferProgress {
        let engine = transfer(path, limit: 524_288)
        let history = History()
        do {
            try await engine.run { report in
                history.append(report)
                if report.downloaded > 65_536 { engine.cancel() }
            }
            XCTFail("Cancellation should interrupt the transfer")
        } catch is CancellationError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(history.reports.contains { $0.bytesPerSecond > 0 })
        return try XCTUnwrap(history.reports.last)
    }

    func testSegmentedResume() async throws {
        let paused = try await pause("range")
        XCTAssertTrue(paused.resumable)
        XCTAssertEqual(paused.bytesPerSecond, 0)
        XCTAssertEqual(paused.connections.count, 8)
        let history = History()
        try await transfer("range").run { history.append($0) }
        let first = try XCTUnwrap(history.reports.first)
        XCTAssertEqual(first.downloaded, paused.downloaded)
        for part in first.connections where part.downloaded > 0 {
            XCTAssertTrue(log.contains("bytes=\(part.offset + part.downloaded)-"))
        }
        let last = try XCTUnwrap(history.reports.last)
        XCTAssertEqual(last.downloaded, Int64(size))
        XCTAssertTrue(last.connections.allSatisfy { $0.state == "Finished" })
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: partials.path), [])
        try verifyContent()
    }

    func testChangedValidatorRestartsCleanly() async throws {
        _ = try await pause("range")
        try Data().write(to: root.appendingPathComponent("changed"))
        let history = History()
        try await transfer("range").run { history.append($0) }
        XCTAssertEqual(history.reports.first?.downloaded, 0)
        XCTAssertEqual(try Data(contentsOf: file), Data(repeating: 42, count: size))
    }

    func testNonresumableResponses() async throws {
        for path in ["single", "unknown", "weak"] {
            let history = History()
            try await transfer(path).run { history.append($0) }
            XCTAssertEqual(history.reports.first?.resumable, false)
            XCTAssertEqual(history.reports.last?.connections.count, 1)
            XCTAssertEqual(history.reports.last?.total, Int64(size))
            try verifyContent()
            try FileManager.default.removeItem(at: file)
        }
        XCTAssertEqual(log.components(separatedBy: "/single ").count - 1, 1)
    }

    func testDateValidator() async throws {
        let history = History()
        try await transfer("date", connections: 3).run { history.append($0) }
        XCTAssertEqual(history.reports.last?.resumable, true)
        XCTAssertEqual(history.reports.last?.connections.count, 3)
        XCTAssertTrue(log.contains("Sun, 06 Nov 1994"))
        try verifyContent()
    }

    func testZeroLength() async throws {
        let history = History()
        try await transfer("zero").run { history.append($0) }
        XCTAssertEqual(history.reports.last?.total, 0)
        XCTAssertTrue(try Data(contentsOf: file).isEmpty)
    }

    func testNoMixedOrTruncatedFiles() async throws {
        for path in ["mutate", "wrong", "short", "ignored"] {
            do {
                try await transfer(path).run { _ in }
                XCTFail("Published an invalid response from \(path)")
            } catch {
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            }
        }
    }

    func testExpired() async throws {
        do {
            try await transfer("expired").run { _ in }
            XCTFail("Expected an expired link")
        } catch TransferError.expired(410) {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testRedirectStripsCredentials() async throws {
        var request = URLRequest(url: base.appendingPathComponent("redirect"))
        request.setValue("Basic Zm9vOmJhcg==", forHTTPHeaderField: "Authorization")
        request.setValue("private", forHTTPHeaderField: "X-Secret")
        let engine = HTTPTransfer(request: request, destination: file, partialDirectory: partials)
        try await engine.run { _ in }
        try verifyContent()
    }

    func testNeverOverwrite() async throws {
        let bytes = Data("keep".utf8)
        let path = file
        for _ in 0...1 {
            do {
                try await transfer("range").run { _ in
                    try? bytes.write(to: path, options: .withoutOverwriting)
                }
                XCTFail("Expected a name conflict")
            } catch TransferError.destinationExists {}
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
    }

    func testLimitAndRuntimeUpdates() async throws {
        let start = Date()
        try await transfer("small", limit: 65_536).run { _ in }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.4)
        try FileManager.default.removeItem(at: file)
        let engine = transfer("small", limit: 1)
        let change = Task {
            try await Task.sleep(nanoseconds: 100_000_000)
            engine.setSpeedLimit(nil)
        }
        try await engine.run { _ in }
        try await change.value
        XCTAssertEqual(try Data(contentsOf: file).count, 32_768)
    }

    func testSharedPerFileBudget() async throws {
        let start = Date()
        try await transfer("range", limit: 2_097_152).run { _ in }
        XCTAssertGreaterThan(Date().timeIntervalSince(start), 1.7)
        XCTAssertEqual(log.components(separatedBy: "/range ").count - 1, 9)
        try verifyContent()
    }

    func testPlainHTTPNeverUsesStoredCredentials() async throws {
        let credential = URLCredential(user: "fixture", password: "example", persistence: .none)
        let engine = HTTPTransfer(request: URLRequest(url: base.appendingPathComponent("auth")),
                                  destination: file, partialDirectory: partials, credential: { credential })
        do {
            try await engine.run { _ in }
            XCTFail("Expected an authentication challenge")
        } catch TransferError.httpStatus(401) {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(log.components(separatedBy: "/auth ").count - 1, 1)
    }

    func testRejectEmbeddedLoginAndNonWebSchemes() async throws {
        for link in ["https://username:secret@localhost/", "file:///etc/hosts", "ftp://localhost/"] {
            let request = URLRequest(url: try XCTUnwrap(URL(string: link)))
            do {
                try await HTTPTransfer(request: request, destination: file, partialDirectory: partials)
                    .run { _ in }
                XCTFail("Expected rejection of invalid source")
            } catch TransferError.invalidRequest {}
        }
        XCTAssertTrue(log.isEmpty)
    }

    func testTaskCancellationAndConcurrentDirectoryLock() async throws {
        let engine = transfer("slow", limit: 1)
        let running = Task { try await engine.run { _ in } }
        defer { running.cancel() }
        for _ in 0..<100 where log.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(log.contains("/slow"))
        do {
            try await transfer("slow").run { _ in }
            XCTFail("A concurrent transfer reused the same files")
        } catch TransferError.alreadyRunning {}
        running.cancel()
        do {
            try await running.value
            XCTFail("The transfer should have been cancelled")
        } catch is CancellationError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try await transfer("small").run { _ in }
    }

    func testRefusesPartSymlink() async throws {
        _ = try await pause("range")
        let files = FileManager.default
        let entries = try files.contentsOfDirectory(at: partials, includingPropertiesForKeys: nil)
        let part = try XCTUnwrap(entries.first { $0.pathExtension == "part" })
        let important = root.appendingPathComponent("important")
        let expected = Data("keep".utf8)
        try expected.write(to: important)
        try files.removeItem(at: part)
        try files.createSymbolicLink(at: part, withDestinationURL: important)
        do {
            try await transfer("range").run { _ in }
            XCTFail("Accepted a symlink in the private part directory")
        } catch {
            XCTAssertEqual(try Data(contentsOf: important), expected)
            XCTAssertFalse(files.fileExists(atPath: file.path))
        }
    }

    func testSingleStreamRestartsWithoutAppending() async throws {
        let paused = try await pause("single")
        XCTAssertFalse(paused.resumable)
        let history = History()
        try await transfer("single").run { history.append($0) }
        XCTAssertEqual(history.reports.first?.downloaded, 0)
        try verifyContent()
    }

    func testImmediateCancellation() async throws {
        for _ in 0..<12 {
            let engine = transfer("slow")
            let worker = Task { try await engine.run { _ in } }
            await Task.yield()
            engine.cancel()
            do {
                try await worker.value
                XCTFail("Expected cancellation")
            } catch is CancellationError {}
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }
}
