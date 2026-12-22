import Foundation
import IDMBridgeProtocol
#if os(macOS)
import AppKit
#endif

// Native messaging starts one helper per sendNativeMessage call. Only a
// length-prefixed reply may be written to stdout.
private func readBytes(_ count: Int) throws -> Data {
    var data = Data()
    while data.count < count {
        guard let part = try FileHandle.standardInput.read(upToCount: count - data.count),
              !part.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        data.append(part)
    }
    return data
}

private func process() throws -> Bool {
    let length = try readBytes(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
    guard length > 0, length <= BrowserMessage.maximumSize else { return false }
    let message = try BrowserMessage.decode(readBytes(Int(length)))
    guard message.browser != "Safari" else { return false }

    #if os(macOS)
    guard IDMRuntime.supports() else { return false }
    let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    guard app.pathExtension == "app", Bundle(url: app)?.bundleIdentifier == "com.krishnabhunia.idm"
    else { return false }
    let request = try BrowserMailbox.local().submit(message)
    let launch = NSWorkspace.OpenConfiguration()
    launch.activates = true
    NSWorkspace.shared.openApplication(at: app, configuration: launch) { application, error in
        if application == nil || error != nil { request.resolve(accepted: false) }
    }
    // Pump the main run loop for NSWorkspace's launch completion handler.
    while request.isPending { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
    return request.wait()
    #else
    return false
    #endif
}

let accepted = (try? process()) == true
let reply = Data((accepted ? "{\"accepted\":true}" : "{\"accepted\":false}").utf8)
var length = UInt32(reply.count)
var output = withUnsafeBytes(of: &length) { Data($0) }
output.append(reply)
try? FileHandle.standardOutput.write(contentsOf: output)
