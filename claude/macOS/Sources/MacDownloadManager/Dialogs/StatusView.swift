import DownloadCore
import SwiftUI

/// Boards B5 and B16, the window of one download. Closing it does not stop the download.
struct StatusView: View {
    let id: UUID
    @Environment(AppModel.self) private var model
    @State private var tab = Tab.status

    enum Tab: String, CaseIterable, Identifiable {
        case status = "Download status", speed = "Speed limit", finished = "When finished"
        var id: String { rawValue }
    }

    var body: some View {
        WhileExists(model.manager.item(id)) { item in
            VStack(alignment: .leading, spacing: 0) {
                tabs
                VStack(alignment: .leading, spacing: 13) {
                    switch tab {
                    case .status: DownloadStatusTab(item: item)
                    case .speed: DownloadSpeedTab(item: item)
                    case .finished: DownloadFinishedTab(item: item)
                    }
                }
                .padding(EdgeInsets(top: 14, leading: 16, bottom: 16, trailing: 16))
            }
            .frame(minWidth: 440, idealWidth: 515, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .monospacedDigit()
        }
        .onChange(of: model.statusTabRequest, initial: true) {
            // "Limit speed…" in the list asks for this tab.
            guard model.statusTabRequest == id else { return }
            tab = .speed
            model.statusTabRequest = nil
        }
    }

    private var tabs: some View {
        HStack(spacing: 1) {
            ForEach(Tab.allCases) { tab in
                let isSelected = tab == self.tab
                Button { self.tab = tab } label: {
                    Text(tab.rawValue).fontWeight(isSelected ? .semibold : .regular)
                        .padding(.vertical, 7).padding(.horizontal, 10)
                        .background(isSelected ? Color(nsColor: .windowBackgroundColor) : .clear,
                                    in: UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .background(Color.primary.opacity(0.07))
        .accessibilityRepresentation {
            Picker("Page", selection: $tab) { ForEach(Tab.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
        }
    }
}

private struct DownloadStatusTab: View {
    let item: DownloadItem
    @Environment(AppModel.self) private var model
    @AppStorage("statusWindowShowsDetails") private var showsDetails = true

    private var manager: DownloadManager { model.manager }
    private var stream: MediaPlan? { item.media.flatMap { $0.videoPieces + $0.audioPieces > 0 ? $0 : nil } }

    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            VStack(alignment: .leading, spacing: 5) {
                FactRow("From", item.url.host() ?? "", width: 88)
                FactRow("File size", Format.size(item.totalBytes, isEstimate: item.sizeIsEstimate), width: 88)
                if let stream {
                    if stream.videoPieces > 0 {
                        FactRow("Video", "\(stream.videoPiecesDone) of \(stream.videoPieces) pieces", width: 88)
                    }
                    if stream.audioPieces > 0 {
                        FactRow("Audio", "\(stream.audioPiecesDone) of \(stream.audioPieces) pieces", width: 88)
                    }
                } else {
                    let percent = DialogText.percent(item).map { " (\($0))" } ?? ""
                    FactRow("Downloaded", Format.size(item.receivedBytes) + percent, width: 88)
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                FactRow("Transfer rate", rate, tint: .primary)
                FactRow("Time left", timeLeft)
                switch item.canResume {
                case true?: FactRow("Can resume", "Yes", tint: Theme.accent)
                case false?: FactRow("Can resume", "No", tint: Theme.warning)
                case nil: FactRow("Can resume", "Not known yet")
                }
                if let stream, item.state != .finished {
                    FactRow("Next step", stream.videoPieces > 0 && stream.audioPieces > 0 ? "Join both" : "Join the pieces")
                }
            }
        }
        FlatProgressBar(fraction: item.fraction)
        if let note = DialogText.note(item) { Hint(note) }
        HStack(spacing: 8) {
            Button(showsDetails ? "Hide details" : "Show details") { showsDetails.toggle() }
            Spacer()
            actions
        }
        if showsDetails {
            ConnectionDetails(connections: manager.progress[item.id]?.connections ?? [])
            Hint("Closing this window does not stop the download.")
        }
    }

    @ViewBuilder private var actions: some View {
        switch item.state {
        case .connecting, .downloading, .joining, .waiting, .retrying:
            if manager.bytesLostByPausing([item.id]) > 0 {
                Button("Pause…") { model.pause([item.id]) }
            } else {
                Button("Pause") { model.pause([item.id]) }.mainAction().disabled(item.state == .joining)
            }
        case .notStarted, .paused:
            cancel
            Button("Resume") { manager.resume([item.id]) }.mainAction()
        case .failed:
            cancel
            Button("Try again") { manager.resume([item.id]) }.mainAction()
        case .urlExpired:
            cancel
            Button("Refresh URL…") { model.open(.urlExpired(item.id)) }.mainAction()
        case .finished:
            EmptyView()
        }
    }

    private var cancel: some View { Button("Cancel…") { model.askToRemove([item.id]) } }

    private var rate: String {
        guard item.state.isActive, let progress = manager.progress[item.id] else { return "" }
        return Format.speed(progress.bytesPerSecond)
    }

    private var timeLeft: String {
        guard item.state.isActive else { return "" }
        let seconds = manager.secondsLeft(item.id)
        return item.sizeIsEstimate ? DialogText.roughTime(seconds) : Format.time(seconds)
    }
}

/// "Progress by connection": one bar and one table row for each.
private struct ConnectionDetails: View {
    let connections: [ConnectionProgress]
    private static let rowHeight: CGFloat = 26

    var body: some View {
        if connections.isEmpty {
            Hint("Connections appear here while the file is downloading.")
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("Progress by connection").fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                HStack(spacing: 1) {
                    ForEach(connections) { connection in
                        GeometryReader { space in
                            ZStack(alignment: .leading) {
                                Theme.track
                                Theme.accentFill.frame(width: space.size.width * fraction(connection))
                            }
                        }
                    }
                }
                .frame(height: 26)
                .accessibilityHidden(true)
            }
            VStack(spacing: 0) {
                row("No.", "Downloaded", "Rate", "Info").font(.system(size: 12, weight: .semibold))
                    .background(Color.primary.opacity(0.07)).accessibilityHidden(true)
                Divider()
                if connections.count > 8 {
                    ScrollView { rows }.frame(height: 8 * Self.rowHeight)
                } else {
                    rows
                }
            }
            .clipShape(.rect(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)) }
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(connections.enumerated()), id: \.element.id) { index, connection in
                let text = DialogText.connection(connection)
                let rate = connection.phase == .receiving ? Format.speed(connection.bytesPerSecond) : ""
                row("\(index + 1)", text.downloaded, rate, text.info)
                    .background(Color.primary.opacity(index % 2 == 1 ? 0.03 : 0))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Connection \(index + 1)")
                    .accessibilityValue([text.downloaded, rate, text.info].filter { !$0.isEmpty }.joined(separator: ", "))
            }
        }
    }

    private func row(_ number: String, _ downloaded: String, _ rate: String, _ info: String) -> some View {
        HStack(spacing: 9) {
            Text(number).frame(width: 40, alignment: .leading)
            Text(downloaded).frame(minWidth: 130, maxWidth: .infinity, alignment: .leading)
            Text(rate).frame(width: 86, alignment: .leading)
            Text(info).frame(minWidth: 100, maxWidth: .infinity, alignment: .leading)
        }
        .lineLimit(1)
        .padding(.horizontal, 9)
        .frame(height: Self.rowHeight)
    }

    private func fraction(_ connection: ConnectionProgress) -> Double {
        if connection.phase == .done { return 1 }
        guard let length = connection.length, length > 0 else { return 0 }
        return min(1, Double(connection.received) / Double(length))
    }
}

private struct DownloadSpeedTab: View {
    let item: DownloadItem
    @Environment(AppModel.self) private var model
    @State private var pickedUnit: Unit?
    /// Offered again when the limit is switched off and on.
    @State private var lastLimit: Int64 = 5_000_000

    enum Unit: Int64, CaseIterable, Identifiable {
        case megabytes = 1_000_000, kilobytes = 1_000
        var id: Int64 { rawValue }
        var name: String { self == .megabytes ? "MB/s" : "KB/s" }
    }

    private var manager: DownloadManager { model.manager }
    private var limit: Int64 { item.speedLimit ?? lastLimit }
    private var unit: Unit { pickedUnit ?? (limit >= Unit.megabytes.rawValue ? .megabytes : .kilobytes) }

    var body: some View {
        Toggle("Limit the speed of this download", isOn: Binding(
            get: { item.speedLimit != nil },
            set: { $0 ? apply(lastLimit) : manager.setSpeedLimit(nil, keepsAfterPause: item.keepsSpeedLimit, for: item.id) }
        ))
        HStack(spacing: 8) {
            TextField("Speed limit for this download", value: amount, format: .number.precision(.fractionLength(0...2)))
                .textFieldStyle(.roundedBorder).frame(width: 64)
            Picker("Unit", selection: Binding(get: { unit }, set: { change(to: $0) })) {
                ForEach(Unit.allCases) { Text($0.name).tag($0) }
            }
            .frame(width: 90)
        }
        .labelsHidden()
        .padding(.leading, 24)
        .disabled(item.speedLimit == nil)
        Toggle("Remember the limit if I pause and resume", isOn: Binding(
            get: { item.keepsSpeedLimit },
            set: { manager.setSpeedLimit(item.speedLimit, keepsAfterPause: $0, for: item.id) }
        ))
        .disabled(item.speedLimit == nil)
        VStack(alignment: .leading, spacing: 8) {
            Text("Connections").fontWeight(.semibold).accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                Text("Use up to")
                Picker("Connections", selection: Binding(get: { connections }, set: { manager.setConnections($0, for: item.id) })) {
                    ForEach(Set([1, 2, 4, 6, 8, connections]).sorted(), id: \.self) { Text("\($0)").tag($0) }
                }
                .labelsHidden().frame(width: 70)
                Text("connections for this file")
            }
        }
        Hint("More connections help only when the server allows them.")
        Hint("This limit replaces the “each download” limit. The total limit always applies.")
    }

    private var amount: Binding<Double> {
        Binding(get: { Double(limit) / Double(unit.rawValue) },
                set: { if $0 > 0 { apply(Int64($0 * Double(unit.rawValue))) } })
    }

    /// The number for this file, else the one from Settings for its server.
    private var connections: Int {
        let settings = manager.settings
        return item.connections
            ?? settings.serverRules.filter { SitePattern($0.host).matches(item.url) }
                .max { SitePattern($0.host).specificity < SitePattern($1.host).specificity }?.connections
            ?? settings.connections
    }

    private func apply(_ bytesPerSecond: Int64) {
        lastLimit = bytesPerSecond
        manager.setSpeedLimit(bytesPerSecond, keepsAfterPause: item.keepsSpeedLimit, for: item.id)
    }

    /// Keeps the number: "5 MB/s" becomes "5 KB/s".
    private func change(to newUnit: Unit) {
        let newLimit = Int64(Double(limit) / Double(unit.rawValue) * Double(newUnit.rawValue))
        pickedUnit = newUnit
        apply(newLimit)
    }
}

private struct DownloadFinishedTab: View {
    let item: DownloadItem
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Toggle("Show the finished window", isOn: option(\.showWindow, usual: \.showsFinishedWindow))
            Toggle("Show a notification", isOn: option(\.notify, usual: \.notifiesWhenFinished))
            Toggle("Play a sound", isOn: option(\.playSound, usual: \.playsSound))
            Toggle("Open the file", isOn: Binding(get: { item.completion.openFile }, set: { set(\.openFile, to: $0) }))
        }
        Hint("To sleep or shut down the Mac after all downloads, use the bar at the bottom of the main window.")
    }

    /// Follows Settings until it is changed for this download.
    private func option(_ option: WritableKeyPath<CompletionOptions, Bool?> & Sendable,
                        usual: KeyPath<AppSettings, Bool> & Sendable) -> Binding<Bool> {
        Binding(get: { item.completion[keyPath: option] ?? model.manager.settings[keyPath: usual] }, set: { set(option, to: $0) })
    }

    private func set<Value>(_ option: WritableKeyPath<CompletionOptions, Value>, to value: Value) {
        var completion = item.completion
        completion[keyPath: option] = value
        model.manager.setCompletion(completion, for: item.id)
    }
}
