import DownloadCore
import Foundation

// Started by the browser. Anything else printed to standard output would break the connection.
signal(SIGPIPE, SIG_IGN)

HostRelay(input: STDIN_FILENO, output: STDOUT_FILENO, socketURL: AppIdentity.bridgeSocketURL) {
    #if os(macOS)
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    // -g: the browser stays in front.
    open.arguments = ["-g", "-b", AppIdentity.bundleIdentifier]
    open.standardInput = FileHandle.nullDevice
    open.standardOutput = FileHandle.nullDevice
    open.standardError = FileHandle.nullDevice
    try? open.run()
    #endif
}.run()
