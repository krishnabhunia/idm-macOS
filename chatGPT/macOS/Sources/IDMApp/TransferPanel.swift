import AppKit
import SwiftUI
import IDMCore
import TransferKit

struct TransferPanel: View {
    @ObservedObject var model: Manager
    let item: Download
    @State private var tab = 0
    @State private var expanded = true

    private var live: TransferProgress? { model.progress[item.id] }
    private var running: Bool { item.status == .running }
    private var rate: Double { running ? live?.bytesPerSecond ?? 0 : 0 }
    private var status: String { Format.status(item, library: model.library) }
    private var accent: Color { item.status == .paused ? .orange : .idm }

    var body: some View {
        Panel(title: "\(status)  \(item.name)", onClose: { model.showDetails = false }) {
            HStack(spacing: 0) {
                tabButton(0, "Download status")
                tabButton(1, "Speed limiter")
                tabButton(2, "When finished")
                Spacer(minLength: 0)
            }.padding(.horizontal, 10).background(Color.idm.opacity(0.09))
            switch tab {
            case 1: FileLimit(initial: item.limit, global: model.library.globalLimit, shared: model.library.sharedLimit,
                              cancel: { tab = 0 }) { value in model.setLimit(value, for: item.id); tab = 0 }
            case 2: FinishOptions(initial: item.onFinish, cancel: { tab = 0 }) { action in
                model.setFinishAction(action, for: item.id)
                tab = 0
            }
            default: statusBody
            }
        }
    }

    private func tabButton(_ index: Int, _ label: String) -> some View {
        Button {
            tab = index
        } label: {
            Text(label).fontWeight(tab == index ? .semibold : .regular)
                .lineLimit(1).padding(.horizontal, 12).frame(height: 30)
                .background(tab == index ? Color(nsColor: .controlBackgroundColor) : .clear,
                            in: RoundedRectangle(cornerRadius: 5))
        }.buttonStyle(.plain)
    }

    private var statusBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 6) {
                    metric("From", item.source.host ?? "")
                    metric("File size", Format.size(item.total))
                    metric("Downloaded", Format.size(item.downloaded) + (Format.percent(item).map { " (\($0))" } ?? ""))
                }
                VStack(spacing: 6) {
                    metric(running ? "Transfer rate" : "Status", running ? Format.rate(rate) : status, bold: true)
                    metric("Time left", Format.eta(item, rate))
                    metric("Can resume", item.resumable.map { $0 ? "Yes" : "No" } ?? "Unknown", bold: true)
                }
            }
            if let fraction = item.fraction {
                Bar(fraction: fraction, accent: accent).frame(height: 14).cornerRadius(4)
            } else if running {
                ProgressView().progressViewStyle(.linear)
            }
            if let failure = item.failure {
                Text(failure).foregroundColor(.red).fixedSize(horizontal: false, vertical: true)
            }
            if item.status == .paused && item.resumable == false {
                Text("This server cannot safely resume. Resume will restart from the beginning.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            actions
            if expanded, let parts = live?.connections, !parts.isEmpty {
                connections(parts)
            }
            if !item.note.isEmpty { Text(item.note).textSelection(.enabled) }
            if !running && item.status != .paused {
                Text(item.destination.path).foregroundStyle(.secondary).lineLimit(1)
                    .truncationMode(.middle).help(item.destination.path).textSelection(.enabled)
            }
        }.padding(15)
    }

    private func metric(_ name: String, _ value: String, bold: Bool = false) -> some View {
        HStack(spacing: 4) {
            Text(name).foregroundStyle(.secondary).frame(width: 92, alignment: .leading)
            Text(value.isEmpty ? "—" : value)
                .fontWeight(bold ? .semibold : .regular)
                .lineLimit(1).minimumScaleFactor(0.85).help(value)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.font(.system(size: 12.5))
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            if live != nil {
                Button(expanded ? "Hide details" : "Show details") { expanded.toggle() }
            }
            switch item.status {
            case .running:
                Button("Pause") { model.pause(item.id) }.buttonStyle(.borderedProminent)
            case .queued:
                Button("Schedule") { model.tool = .scheduler }
                Button("Start now") { model.start(item.id) }.buttonStyle(.borderedProminent)
            case .paused, .failed:
                if item.status == .failed { Button("Edit…") { model.repair(item) } }
                Button(item.status == .paused ? "Resume" : "Retry") { model.start(item.id) }
                    .buttonStyle(.borderedProminent).disabled(model.active[item.id] != nil)
            case .expired:
                Button("Update link") { model.repair(item) }.buttonStyle(.borderedProminent)
            case .finished:
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.destination]) }
                Button("Done") { model.showDetails = false }.buttonStyle(.borderedProminent)
            }
            if item.status != .finished {
                Button("Cancel") { model.remove(item, cancel: true) }
            }
        }
    }

    private func connections(_ parts: [ConnectionProgress]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Progress by connection").fontWeight(.semibold)
            HStack(spacing: 1) {
                ForEach(parts) { part in
                    Bar(fraction: Double(part.downloaded) / Double(max(1, part.total ?? 1)), accent: accent)
                }
            }.frame(height: 24)
            VStack(spacing: 0) {
                connectionLine("No.", "Downloaded", "Rate", "Info")
                    .fontWeight(.semibold).background(Color.idm.opacity(0.09))
                ForEach(parts) { part in
                    let amount = Format.size(part.downloaded) + (part.total.map { " of \(Format.size($0))" } ?? "")
                    connectionLine("\(part.id)", amount, running ? Format.rate(part.bytesPerSecond) : "—",
                                   running ? part.state : item.status.rawValue)
                }
            }.overlay(Rectangle().strokeBorder(Color.secondary.opacity(0.25)))
        }.padding(.top, 3)
    }

    private func connectionLine(_ number: String, _ amount: String, _ speed: String, _ info: String) -> some View {
        HStack(spacing: 6) {
            Text(number).frame(width: 35, alignment: .leading)
            Text(amount).frame(maxWidth: .infinity, alignment: .leading)
            Text(speed).frame(width: 85, alignment: .leading)
            Text(info).frame(width: 105, alignment: .leading)
        }
        .font(.system(size: 12)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        .padding(.horizontal, 9).frame(height: 22)
    }
}

private struct Bar: View {
    let fraction: Double
    let accent: Color

    var body: some View {
        GeometryReader { frame in
            ZStack(alignment: .leading) {
                accent.opacity(0.18)
                accent.frame(width: frame.size.width * min(max(fraction, 0), 1))
            }
        }
        .accessibilityElement().accessibilityLabel("Progress")
        .accessibilityValue(Text(fraction, format: .percent))
    }
}

private struct FileLimit: View {
    let global: Int64?
    let shared: Bool
    let cancel: () -> Void
    let apply: (Int64?) -> Void
    @State private var enabled: Bool
    @State private var speed: Double

    init(initial: Int64?, global: Int64?, shared: Bool, cancel: @escaping () -> Void, apply: @escaping (Int64?) -> Void) {
        self.global = global
        self.shared = shared
        self.cancel = cancel
        self.apply = apply
        _enabled = State(initialValue: initial != nil)
        _speed = State(initialValue: Double(initial ?? 5_000_000) / 1_000_000)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Limit this download’s speed", isOn: $enabled)
            HStack {
                Text("Maximum speed")
                TextField("Speed", value: $speed, format: .number)
                    .textFieldStyle(.roundedBorder).frame(width: 94).disabled(!enabled)
                Text("MB/s")
            }
            Text(global.map { shared ? "All transfers share \(Format.size($0))/s. A lower file limit applies." : "The toolbar limit is \(Format.size($0))/s. The lower limit applies." }
                 ?? "This limit applies only to the selected download.").foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                Button("Apply") { apply(enabled ? Int64((speed * 1_000_000).rounded()) : nil) }
                    .buttonStyle(.borderedProminent)
                    .disabled(enabled && !(0.000001...10000).contains(speed))
            }
        }.padding(16)
    }
}

private struct FinishOptions: View {
    let cancel: () -> Void
    let apply: (FinishAction) -> Void
    @State private var choice: FinishAction

    init(initial: FinishAction, cancel: @escaping () -> Void, apply: @escaping (FinishAction) -> Void) {
        self.cancel = cancel
        self.apply = apply
        _choice = State(initialValue: initial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("After this download finishes", selection: $choice) {
                ForEach(FinishAction.allCases, id: \.self) { value in Text(value.rawValue).tag(value) }
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                Button("Apply") { apply(choice) }.buttonStyle(.borderedProminent)
            }
        }.padding(16)
    }
}
