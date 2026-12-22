import Foundation

@main
struct ProtocolTests {
    static func decode(_ url: String, _ browser: String = "Chrome", _ filename: String = "archive.zip") throws -> BrowserMessage {
        let dict: [String: Any] = [
            "browser": browser, "action": "download", "files": [["url": url, "filename": filename]]
        ]
        return try BrowserMessage.decode(JSONSerialization.data(withJSONObject: dict))
    }

    static func main() throws {
        precondition(!IDMRuntime.supports(macOS: .init(majorVersion: 26, minorVersion: 9, patchVersion: 9)))
        precondition(IDMRuntime.supports(macOS: .init(majorVersion: 27, minorVersion: 0, patchVersion: 0)))
        precondition(IDMRuntime.supports(macOS: .init(majorVersion: 28, minorVersion: 0, patchVersion: 0)))
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let box = try BrowserMailbox(root: root, safari: false)
        let url = "https://example.org/archive.zip"
        let message = try decode(url)
        for invalid in ["file:///tmp/input", "data:text/plain,input", "relative", "http://name:pw@example.org/",
                        url + "#secret", url + "?api_key=secret", url + "?password=secret"] {
            precondition((try? decode(invalid)) == nil, invalid)
        }
        precondition((try? decode(url, "Other")) == nil)
        precondition((try? decode(url, "Chrome", "../other")) == nil)
        precondition((try? box.submit(message)) == nil, "monitoring must be enabled first")
        box.announce { $0 == "Chrome" }
        precondition((try? box.submit(decode(url, "Firefox"))) == nil)
        precondition((try? box.submit(decode(url, "Safari"))) == nil)
        let first = try box.submit(message)
        let second = try box.submit(message)
        let directory = root.appendingPathComponent("IDM/BrowserInbox")
        let permissions = try fm.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber
        precondition(permissions?.intValue == 0o700)
        let pending = box.pending(excluding: [])
        precondition(pending.count == 2 && first.id != second.id)
        precondition(box.pending(excluding: [second.id]).map(\.id) == [first.id])
        let request = pending.first { $0.id == first.id }!
        precondition(request.isPending)
        precondition(request.resolve(accepted: true))
        precondition(!request.isPending && !request.resolve(accepted: false))
        precondition(first.wait())
        precondition(second.resolve(accepted: false))
        precondition(!second.wait())
        precondition(box.pending(excluding: []).isEmpty)

        let third = try box.submit(message)
        DispatchQueue.concurrentPerform(iterations: 32) { i in
            third.resolve(accepted: i % 2 == 0)
        }
        let decisions = try fm.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix(third.id.uuidString) }
        precondition(decisions.count == 1)
        precondition(third.wait() == decisions[0].hasSuffix(".accepted"))
        // A browser disconnect must invalidate its queued prompt.
        func abandoned() throws -> Incoming {
            let client = try box.submit(message)
            return withExtendedLifetime(client) {
                box.pending(excluding: []).first { $0.id == client.id }!
            }
        }
        let lost = try abandoned()
        precondition(!lost.isPending)
        precondition(!lost.resolve(accepted: true))
        box.announce { _ in false }
        precondition((try? box.submit(message)) == nil)

        let safari = try BrowserMailbox(root: root.appendingPathComponent("Group"), safari: true)
        safari.announce { _ in true }
        precondition((try? safari.submit(message)) == nil)
        let link = try safari.submit(decode(url, "Safari"))
        precondition(safari.pending(excluding: []).count == 1)
        safari.endSession()
        precondition(!link.isPending && !link.wait())
        precondition((try? safari.submit(decode(url, "Safari"))) == nil)
        print("Passed browser validation, opt-in, folder permissions, concurrent decisions and Safari isolation.")
    }
}
