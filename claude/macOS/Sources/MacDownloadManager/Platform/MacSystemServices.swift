import AppKit
import CoreServices
import DownloadCore
import IOKit
import IOKit.pwr_mgt

@MainActor
final class MacSystemServices: SystemServices {
    private var awakeActivity: (any NSObjectProtocol)?

    func setKeepsAwake(_ awake: Bool) {
        if awake, awakeActivity == nil {
            awakeActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled], reason: "Downloading files")
        } else if !awake, let activity = awakeActivity {
            ProcessInfo.processInfo.endActivity(activity)
            awakeActivity = nil
        }
    }

    func sleepNow() throws {
        let port = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
        guard port != 0 else { throw SystemError.cannotSleep }
        defer { IOServiceClose(port) }
        guard IOPMSleepSystem(port) == kIOReturnSuccess else { throw SystemError.cannotSleep }
    }

    /// Asks `loginwindow`, as the Apple menu does, so other apps can still save their work or stop it.
    func shutDown() throws {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEShutDown), targetDescriptor: Self.loginWindow,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        _ = try event.sendEvent(options: [.noReply], timeout: 30)
    }

    /// Shows the macOS question "wants to control loginwindow" while the user is there to answer it,
    /// not at night when the downloads are done.
    static func askToAllowShutDown() {
        Task.detached {
            let target = loginWindow
            withExtendedLifetime(target) {
                _ = AEDeterminePermissionToAutomateTarget(
                    target.aeDesc, AEEventClass(kCoreEventClass), AEEventID(kAEShutDown), true)
            }
        }
    }

    private nonisolated static var loginWindow: NSAppleEventDescriptor {
        NSAppleEventDescriptor(bundleIdentifier: "com.apple.loginwindow")
    }

    func quit() { NSApp.terminate(nil) }

    func markAsDownloaded(_ file: URL, from source: URL, page: URL?) {
        var quarantine: [String: Any] = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
            kLSQuarantineAgentNameKey as String: AppIdentity.displayName,
            kLSQuarantineAgentBundleIdentifierKey as String: AppIdentity.bundleIdentifier,
            kLSQuarantineDataURLKey as String: Self.withoutLogin(source),
        ]
        if let page { quarantine[kLSQuarantineOriginURLKey as String] = Self.withoutLogin(page) }
        var values = URLResourceValues()
        values.quarantineProperties = quarantine
        var file = file
        // Some disks (FAT, network shares) can't store this. The download itself is still good.
        try? file.setResourceValues(values)
    }

    /// `https://user:password@host/` must not end up in the file's attributes.
    nonisolated static func withoutLogin(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        parts.user = nil
        parts.password = nil
        return parts.url ?? url
    }

    func moveToTrash(_ file: URL) throws {
        try FileManager.default.trashItem(at: file, resultingItemURL: nil)
    }

    func open(_ file: URL) { NSWorkspace.shared.open(file) }

    func freeSpace(at folder: URL) -> Int64? {
        // The folder may not exist yet: ask its nearest parent.
        var place = folder.standardizedFileURL
        while !FileManager.default.fileExists(atPath: place.path(percentEncoded: false)), place.pathComponents.count > 1 {
            place.deleteLastPathComponent()
        }
        let values = try? place.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // Disks that are not APFS report 0 for "important usage".
        if let space = values?.volumeAvailableCapacityForImportantUsage, space > 0 { return space }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }
}

enum SystemError: LocalizedError {
    case cannotSleep

    var errorDescription: String? { "macOS refused to put the Mac to sleep." }
}
