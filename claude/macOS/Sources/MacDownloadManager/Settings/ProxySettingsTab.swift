import DownloadCore
import SwiftUI

struct ProxySettingsTab: View {
    @Environment(AppModel.self) private var model
    @State private var password = ""
    /// The password in Keychain. Nil until it has been read, which happens only when a proxy of the user's own is chosen.
    @State private var savedPassword: String?
    @State private var problem: String?
    @State private var isTesting = false
    @State private var testResult: TestResult?
    @FocusState private var editsPassword: Bool

    private struct TestResult: Equatable {
        let text: String
        let worked: Bool
    }

    var body: some View {
        @Bindable var manager = model.manager
        let isCustom = manager.settings.proxy.mode == .custom
        Picker("Proxy", selection: $manager.settings.proxy.mode) {
            Text("Use the proxy from macOS settings").tag(ProxySettings.Mode.system)
            Text("Don’t use a proxy").tag(ProxySettings.Mode.none)
            Text("Use this proxy").tag(ProxySettings.Mode.custom)
        }
        .pickerStyle(.radioGroup).labelsHidden()
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                LabeledField("Type") {
                    Picker("", selection: $manager.settings.proxy.kind) {
                        ForEach(ProxySettings.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .wideMenu()
                }
                .frame(width: 145)
                LabeledField("Server") {
                    TextField("", text: $manager.settings.proxy.server,
                              prompt: Text(verbatim: "proxy.example.org").foregroundStyle(isCustom ? .secondary : .tertiary))
                        .textFieldStyle(.roundedBorder)
                }
                LabeledField("Port") {
                    NumberBox("Port", value: $manager.settings.proxy.port.asDouble, in: 1...65535, width: 80)
                }
            }
            HStack(spacing: 10) {
                LabeledField("User name") {
                    TextField("", text: $manager.settings.proxy.userName).textFieldStyle(.roundedBorder)
                }
                LabeledField("Password") {
                    SecureField("", text: $password).textFieldStyle(.roundedBorder)
                        .focused($editsPassword)
                        .onSubmit(savePassword)
                        .onChange(of: editsPassword) { if !editsPassword { savePassword() } }
                }
            }
            LabeledField("Don’t use it for") { HostListBox($manager.settings.proxy.exceptions) }
            if let problem { ProblemText(problem) }
        }
        .padding(.leading, 24)
        .disabled(!isCustom)
        .onChange(of: isCustom, initial: true) { if isCustom { readPassword() } }
        .onChange(of: manager.settings.proxy) { testResult = nil }
        .onDisappear(perform: savePassword)
        HStack(spacing: 10) {
            Button(isTesting ? "Testing…" : "Test connection") { test() }.disabled(isTesting)
            if let testResult { Text(testResult.text).foregroundStyle(testResult.worked ? Theme.accent : Theme.error) }
        }
    }

    private func readPassword() {
        guard savedPassword == nil else { return }
        do {
            let saved = try KeychainStore().password(for: ProxySettings.passwordID) ?? ""
            savedPassword = saved
            password = saved
        } catch {
            problem = "The password couldn’t be read from Keychain: \(error.localizedDescription)"
        }
    }

    private func savePassword() {
        guard password != savedPassword ?? "" else { return }
        do {
            try KeychainStore().setPassword(password.isEmpty ? nil : password, for: ProxySettings.passwordID)
            savedPassword = password
            problem = nil
        } catch {
            problem = "The password couldn’t be saved in Keychain: \(error.localizedDescription)"
        }
    }

    /// Asks Apple's website for its headers, the same way a download would.
    private func test() {
        savePassword()
        let proxy = model.manager.settings.proxy
        if proxy.mode == .custom, proxy.server.isEmpty {
            testResult = TestResult(text: "Type the name of the proxy server first.", worked: false)
            return
        }
        let configuration = HTTPSupport.configuration(proxy: proxy, proxyPassword: password.isEmpty ? nil : password)
        configuration.timeoutIntervalForRequest = 15
        var request = HTTPSupport.request(URL(string: "https://www.apple.com/")!, context: RequestContext())
        request.httpMethod = "HEAD"
        request.timeoutInterval = 15
        isTesting = true
        testResult = nil
        Task {
            let session = URLSession(configuration: configuration)
            defer {
                session.finishTasksAndInvalidate()
                isTesting = false
            }
            do {
                let (_, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<400).contains(status) else { throw HTTPSupport.failure(status: status) }
                testResult = TestResult(text: "It works.", worked: true)
            } catch {
                testResult = TestResult(text: "It doesn’t work: \(Format.failure(HTTPSupport.failure(error))).", worked: false)
            }
        }
    }
}
