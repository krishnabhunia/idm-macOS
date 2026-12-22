import AppKit
import Security
import SwiftUI

/// Keychain metadata holds only an HTTPS origin. Both the account name and
/// password belong to the protected value, never the download library.
enum SiteLogins {
    private struct Login: Codable {
        let username: String
        let password: String
    }

    private struct KeychainError: LocalizedError {
        let status: OSStatus

        var errorDescription: String? {
            switch status {
            case errSecDuplicateItem:
                return "A login already exists for this site. Edit that login instead."
            case errSecItemNotFound:
                return "This login is no longer available. Reopen Site logins to refresh the list."
            case errSecUserCanceled:
                return "Keychain access was cancelled."
            case errSecAuthFailed, errSecInteractionNotAllowed:
                return "Access to the login keychain was denied. Unlock it and try again."
            default:
                return "The Mac keychain could not complete this request (\(status))."
            }
        }
    }

    /// Match the complete authority, including non-default ports. Do not infer
    /// trust for sibling domains, use a path prefix or silently drop a bad port.
    private static func origin(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.absoluteString.lowercased().hasPrefix("https://"),
              var host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if host.contains(":"), !host.hasPrefix("[") { host = "[\(host)]" }
        let raw = url.absoluteString.dropFirst(8).prefix { !"/?#".contains($0) }
        let port = url.port ?? 443
        guard (1...65535).contains(port),
              host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-_:[]".contains($0)) }),
              raw.lowercased() == host + (url.port == nil ? "" : ":\(port)") else { return nil }
        return "https://" + host + (port == 443 ? "" : ":\(port)")
    }

    fileprivate static func site(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = text.contains("://") ? text : "https://" + text
        guard !text.isEmpty, !text.contains("\\"),
              address.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let url = URL(string: address), url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/" else { return nil }
        return origin(url)
    }

    private static func query(_ site: String? = nil) -> [String: Any] {
        var items: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "io.github.krishnabhunia.idm-macos.https-basic.v1",
            kSecAttrSynchronizable as String: false
        ]
        if let site { items[kSecAttrAccount as String] = site }
        return items
    }

    /// Called by the transfer layer. The transport checks the actual HTTP
    /// Basic challenge and refuses cross-origin redirects before using this.
    static func credential(for url: URL) -> URLCredential? {
        guard let site = origin(url) else { return nil }
        var request = query(site)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var object: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &object) == errSecSuccess,
              let bytes = object as? Data,
              let login = try? JSONDecoder().decode(Login.self, from: bytes) else { return nil }
        return URLCredential(user: login.username, password: login.password, persistence: .none)
    }

    fileprivate static func sites() throws -> [String] {
        var request = query()
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitAll
        var object: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &object)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        guard let attributes = object as? [[String: Any]] else { throw KeychainError(status: errSecDecode) }
        return attributes.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }

    fileprivate static func save(_ site: String, username: String, password: String, replacing: Bool) throws {
        let login = Login(username: username, password: password)
        let bytes = try JSONEncoder().encode(login)
        let status: OSStatus
        if replacing {
            let values = [kSecValueData as String: bytes]
            status = SecItemUpdate(query(site) as CFDictionary, values as CFDictionary)
        } else {
            var values = query(site)
            values[kSecValueData as String] = bytes
            values[kSecAttrLabel as String] = "IDM · \(site)"
            status = SecItemAdd(values as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    fileprivate static func remove(_ site: String) throws {
        let status = SecItemDelete(query(site) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
    }
}

struct SiteLoginsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var sites: [String] = []
    @State private var working = false
    @State private var editing = false
    @State private var replacing = false
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var errorMessage: String?
    @State private var removing: String?

    init() {}

    private var loginOK: Bool {
        SiteLogins.site(address) != nil && !username.isEmpty && !username.contains(":")
            && !password.isEmpty && username.rangeOfCharacter(from: .controlCharacters) == nil
            && password.rangeOfCharacter(from: .controlCharacters) == nil
    }

    @MainActor
    private func refresh(after change: @escaping @Sendable () throws -> Void = {}) {
        working = true
        errorMessage = nil
        Task {
            defer { working = false }
            do {
                // Security can wait for the user to unlock the keychain.
                sites = try await Task.detached(priority: .userInitiated) {
                    try change()
                    return try SiteLogins.sites()
                }.value
                closeEditor()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func closeEditor() {
        editing = false
        replacing = false
        address = ""
        username = ""
        password = ""
    }

    @MainActor
    private func save() {
        guard loginOK, let site = SiteLogins.site(address) else { return }
        let account = username
        let secret = password
        let update = replacing
        password = ""
        refresh {
            try SiteLogins.save(site, username: account, password: secret, replacing: update)
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("HTTPS site").foregroundStyle(.secondary)
            TextField("https://files.example.org", text: $address)
                .autocorrectionDisabled()
                .disabled(replacing)
            if !address.isEmpty && SiteLogins.site(address) == nil {
                Text("Enter a host, optionally with a port. Omit the path and login details.")
                    .font(.callout).foregroundStyle(.red)
            }
            TextField("Username", text: $username).autocorrectionDisabled()
            SecureField("Password", text: $password)
            if username.contains(":") {
                Text("HTTP Basic usernames cannot contain a colon.").font(.callout).foregroundStyle(.red)
            }
            Text("IDM uses this login only for HTTP Basic authentication at the exact HTTPS site and port you specify.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func siteRow(_ site: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "lock").foregroundStyle(Color.idm)
            Text(site).lineLimit(1).truncationMode(.middle).help(site)
            Spacer()
            Button("Edit") {
                errorMessage = nil
                editing = true
                replacing = true
                address = site
            }
            Button("Remove", role: .destructive) { removing = site }
        }
        .padding(10)
    }

    @ViewBuilder
    private var listing: some View {
        Text("IDM stores site logins in your Mac’s Keychain. Only the site address appears here.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if !working && sites.isEmpty && errorMessage == nil {
            Text("No saved site logins.")
                .frame(maxWidth: .infinity, minHeight: 62)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
        } else if !sites.isEmpty {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(sites, id: \.self) { site in
                        siteRow(site)
                        if site != sites.last { Divider() }
                    }
                }
            }
            .frame(height: CGFloat(min(sites.count, 5)) * 48)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
        }
    }

    var body: some View {
        ToolSheet("Site logins", width: 540) {
            if editing { editor } else { listing }
            if let errorMessage {
                Text(errorMessage).font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } actions: {
            if working {
                ProgressView().controlSize(.small)
            }
            if editing {
                Spacer()
                Button("Cancel") {
                    errorMessage = nil
                    closeEditor()
                }
                .keyboardShortcut(.cancelAction)
                Button(replacing ? "Update login" : "Save login") { save() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!loginOK)
            } else {
                Button("Add login…") {
                    errorMessage = nil
                    editing = true
                }
                if errorMessage != nil { Button("Retry") { refresh() } }
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .disabled(working)
        .interactiveDismissDisabled(working)
        .onAppear { refresh() }
        .onDisappear { closeEditor() }
        .alert("Remove site login?", isPresented: Binding(
            get: { removing != nil },
            set: { if !$0 { removing = nil } }
        ), presenting: removing) { site in
            Button("Remove", role: .destructive) {
                refresh { try SiteLogins.remove(site) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { site in
            Text("This removes the saved IDM login for \(site) from your Mac’s Keychain.")
        }
    }
}
