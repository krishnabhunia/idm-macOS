import Foundation
import SafariServices

/// Safari routes the WebExtension's runtime.sendNativeMessage to this
/// extension inside the signed app. Never expose a URL scheme or HTTP port.
@objc(IDMSafariHandler)
final class SafariHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let item = context.inputItems.first as? NSExtensionItem
        let payload = item?.userInfo?[SFExtensionMessageKey] as? [String: Any]
        DispatchQueue.global(qos: .userInitiated).async {
            let accepted: Bool
            if IDMRuntime.supports(), let payload,
               let data = try? JSONSerialization.data(withJSONObject: payload),
               let message = try? BrowserMessage.decode(data),
               message.browser == "Safari",
               let mailbox = BrowserMailbox.sharedSafari(),
               let request = try? mailbox.submit(message) {
                accepted = request.wait()
            } else {
                accepted = false
            }
            let result = NSExtensionItem()
            result.userInfo = [SFExtensionMessageKey: ["accepted": accepted]]
            context.completeRequest(returningItems: [result])
        }
    }
}
