import Foundation
import XCTest
@testable import IDMCore

final class LibraryTests: XCTestCase {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var sample: Download {
        Download(source: URL(string: "https://example.org/a.zip")!,
                 destination: root.appendingPathComponent("a.zip"), category: .compressed, queue: "Main")
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    func testRejectUnsafeLinksAndPaths() {
        for bad in ["file:///etc/passwd", "https://user:pw@host.org/a", "javascript:alert(1)",
                    "https://", "http://a.com/a b", "https://example.org:65536/"] {
            XCTAssertNil(Link.parse(bad))
        }
        XCTAssertEqual(Link.parse(" https://example.org/a.zip#position\n"), sample.source)
        for name in ["../../test", "a:b", ".hidden", "/tmp/a.zip", "..", "\n"] {
            let safe = Link.fileName(name, url: sample.source)
            XCTAssertFalse(safe.hasPrefix(".") || safe.contains("/") || safe.contains(":") || safe.isEmpty)
        }
        XCTAssertEqual(Category.detect("example.tar.GZ"), .compressed)
        XCTAssertEqual(Category.detect("Example.mov"), .video)
    }

    func testNoOverwrites() throws {
        var library = Library(folder: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("saved".utf8).write(to: sample.destination)
        var entry = sample
        entry.destination = library.available(entry.destination)
        XCTAssertEqual(entry.name, "a (1).zip")
        library.items.append(entry)
        XCTAssertEqual(library.available(sample.destination).lastPathComponent, "a (2).zip")
        XCTAssertTrue(library.contains(entry.source))
        XCTAssertFalse(library.contains(entry.source, except: entry.id))
        library.items.removeAll()
        XCTAssertEqual(try Data(contentsOf: sample.destination), Data("saved".utf8))
    }

    func testQueueScopeAndSchedule() {
        var library = Library(folder: root)
        let main = sample
        var night = sample
        night.queue = "Night"
        night.status = .running
        var complete = sample
        complete.status = .finished
        var paused = sample
        paused.status = .paused
        library.items = [main, night, complete, paused]
        XCTAssertEqual(library.targets(in: "Main", start: true), [main.id, paused.id])
        XCTAssertEqual(library.targets(in: "Main", start: false), [])
        XCTAssertEqual(library.targets(in: nil, start: false), [night.id])
        XCTAssertEqual(library.items.filter { $0.matches("Unfinished") }.count, 3)
        XCTAssertTrue(night.matches("Night queue"))
        XCTAssertFalse(night.matches("Main queue"))
        let now = Date()
        library.schedules = ["Main": now.addingTimeInterval(60), "Night": now]
        XCTAssertEqual(library.dueQueues(at: now), ["Night"])
        XCTAssertEqual(library.dueQueues(at: now), [])
        XCTAssertEqual(library.dueQueues(at: now.addingTimeInterval(120)), ["Main"])
    }

    func testPersistenceAndInterruptedDownload() throws {
        var library = Library(folder: root)
        var item = sample
        item.status = .running
        item.limit = 500_000
        item.total = 100
        item.downloaded = 30
        item.onFinish = .reveal
        library.globalLimit = 1_000_000
        library.items = [item]
        library.browsers.remove("Safari")
        library.remembered["Video"] = root
        try library.save(in: root)
        let restored = try Library.load(from: root, defaultFolder: root)
        item.status = .paused
        XCTAssertEqual(restored.items, [item])
        XCTAssertEqual(restored.items.first?.fraction, 0.3)
        XCTAssertEqual(restored.folder(for: .video), root)
        XCTAssertFalse(restored.browsers.contains("Safari"))
        XCTAssertEqual(restored.effectiveLimit(for: item), 500_000)
        XCTAssertFalse(restored.items.first!.matches("Finished"))
    }

    func testSharedLimitRebalancesAcrossRunningDownloadsOnly() {
        var library = Library(folder: root)
        library.globalLimit = 8_000_000
        var one = sample
        var two = sample
        one.status = .running
        two.status = .running
        two.limit = 1_000_000
        library.items = [one, two, sample]
        XCTAssertEqual(library.effectiveLimit(for: one), 8_000_000)
        library.sharedLimit = true
        XCTAssertEqual(library.effectiveLimit(for: one), 4_000_000)
        XCTAssertEqual(library.effectiveLimit(for: two), 1_000_000)
        library.items[1].status = .paused
        XCTAssertEqual(library.effectiveLimit(for: one), 8_000_000)
    }

    func testDamagedHistoryIsNeverSilentlyReset() throws {
        try Library(folder: root).save(in: root)
        let file = root.appendingPathComponent("library.json")
        try Data("broken".utf8).write(to: file)
        XCTAssertThrowsError(try Library.load(from: root, defaultFolder: root))
        XCTAssertEqual(try String(contentsOf: file), "broken")
    }
}
