import XCTest
import Foundation
import IDMBridgeProtocol
import IDMCore
@testable import IDMApp

final class PromptTests: XCTestCase {
    @MainActor
    private func waitForPrompt(_ manager: Manager) async throws -> FilePrompt {
        for _ in 0..<80 {
            if let prompt = manager.prompt { return prompt }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return try XCTUnwrap(manager.prompt)
    }

    @MainActor
    func testBrowserCancelAndFreshRequestForSameFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let mailbox = try BrowserMailbox(root: root, safari: false)
        let manager = try Manager(root: root, downloads: root, inbox: BrowserInbox(mailboxes: [mailbox]))
        manager.begin()
        defer { manager.shutdown() }
        let data = Data(#"{"browser":"Chrome","action":"download","files":[{"url":"https://example.org/a.zip"}]}"#.utf8)
        let message = try BrowserMessage.decode(data)
        let first = try mailbox.submit(message)
        let prompt = try await waitForPrompt(manager)
        XCTAssertEqual(prompt.request?.browser, "Chrome")
        manager.dismissPrompt()
        XCTAssertFalse(first.isPending)
        XCTAssertFalse(first.wait())
        XCTAssertTrue(manager.library.items.isEmpty)

        let next = try mailbox.submit(message)
        let newPrompt = try await waitForPrompt(manager)
        let source = try XCTUnwrap(newPrompt.url)
        XCTAssertNil(manager.accept(newPrompt, source: source, destination: root.appendingPathComponent("a.zip"),
                                    category: .compressed, note: "Notes", remember: true, queue: "Night"))
        XCTAssertFalse(next.isPending)
        XCTAssertTrue(next.wait())
        XCTAssertNil(manager.prompt)
        XCTAssertEqual(manager.library.items.count, 1)
        let saved = try XCTUnwrap(Library.load(from: root, defaultFolder: root).items.first)
        XCTAssertEqual(saved.queue, "Night")
        XCTAssertEqual(saved.status, .queued)
        XCTAssertEqual(saved.note, "Notes")
        XCTAssertEqual(saved.source, source)
        XCTAssertTrue(manager.active.isEmpty)
    }

    @MainActor
    func testExpiredBrowserDecisionCannotCreateATransfer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let mailbox = try BrowserMailbox(root: root, safari: true)
        let manager = try Manager(root: root, downloads: root, inbox: BrowserInbox(mailboxes: [mailbox]))
        manager.begin()
        defer { manager.shutdown() }
        let data = Data(#"{"browser":"Safari","action":"download","files":[{"url":"https://example.org/b.zip"}]}"#.utf8)
        let client = try mailbox.submit(BrowserMessage.decode(data))
        let form = try await waitForPrompt(manager)
        XCTAssertTrue(client.resolve(accepted: false))
        let source = try XCTUnwrap(form.url)
        _ = manager.accept(form, source: source, destination: root.appendingPathComponent("b.zip"),
                           category: .compressed, note: "", remember: true, queue: "Main")
        XCTAssertFalse(client.wait())
        XCTAssertTrue(manager.library.items.isEmpty)
        XCTAssertTrue(try Library.load(from: root, defaultFolder: root).items.isEmpty)
    }

    @MainActor
    func testManualCancelAndBrowserPreferences() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = try Manager(root: root, downloads: root, inbox: BrowserInbox(mailboxes: []))
        manager.review(URL(string: "https://example.org/a.zip"))
        XCTAssertNil(manager.prompt?.request)
        manager.dismissPrompt()
        XCTAssertNil(manager.prompt)
        XCTAssertTrue(manager.library.items.isEmpty)
        manager.updateSettings(root, ["Edge", "Firefox"])
        manager.setGlobalLimit(5_000_000, shared: true)
        let saved = try Library.load(from: root, defaultFolder: root)
        XCTAssertEqual(saved.browsers, ["Edge", "Firefox"])
        XCTAssertEqual(saved.globalLimit, 5_000_000)
        XCTAssertTrue(saved.sharedLimit)
    }
}
