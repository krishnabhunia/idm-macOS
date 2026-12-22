import AppKit
import DownloadCore
import ServiceManagement
import os

/// "Open the app when I log in".
@MainActor
enum LoginItem {
    static func set(_ isOn: Bool) {
        // Only the built app can be a login item, not the bare program that "swift run" or the tests start.
        guard Bundle.main.bundleIdentifier == AppIdentity.bundleIdentifier else { return }
        let service = SMAppService.mainApp
        do {
            // `.requiresApproval` means the user switched it off in System Settings. That choice stays.
            if isOn, service.status == .notRegistered || service.status == .notFound {
                try service.register()
            } else if !isOn, service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
        } catch {
            Logger(subsystem: AppIdentity.bundleIdentifier, category: "login item")
                .error("Couldn't change the login item: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// True while macOS is opening the app because the user logged in. Ask during launch only.
    static var openedTheApp: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}
