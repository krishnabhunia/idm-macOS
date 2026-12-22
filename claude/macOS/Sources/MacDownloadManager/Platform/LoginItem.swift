import AppKit
import DownloadCore
import ServiceManagement

/// "Open the app when I log in".
@MainActor
enum LoginItem {
    static var isEnabled: Bool { isBuiltApp && SMAppService.mainApp.status == .enabled }

    static func set(_ isOn: Bool) throws {
        guard isBuiltApp else { return }
        let service = SMAppService.mainApp
        // `.requiresApproval` means the user switched it off in System Settings. That choice stays.
        if isOn, service.status == .notRegistered || service.status == .notFound {
            try service.register()
        } else if !isOn, service.status == .enabled || service.status == .requiresApproval {
            try service.unregister()
        }
    }

    /// Not the bare program that "swift run" or the tests start: that can't be a login item.
    private static var isBuiltApp: Bool { Bundle.main.bundleIdentifier == AppIdentity.bundleIdentifier }

    /// True while macOS is opening the app because the user logged in. Ask during launch only.
    static var openedTheApp: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}
