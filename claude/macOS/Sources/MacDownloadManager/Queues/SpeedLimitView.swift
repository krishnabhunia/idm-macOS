import DownloadCore
import SwiftUI

struct SpeedLimitView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var manager = model.manager
        let speed = manager.settings.speed
        VStack(alignment: .leading, spacing: 13) {
            Toggle("Limit the total speed of all downloads", isOn: $manager.settings.speed.appliesToTotal)
            RateField("Total limit", unitLabel: "Unit", bytesPerSecond: $manager.settings.speed.total)
                .padding(.leading, 24).disabled(!speed.appliesToTotal)
            Toggle("Limit each download", isOn: $manager.settings.speed.appliesToEach)
            RateField("Limit for each", unitLabel: "Unit for each", bytesPerSecond: $manager.settings.speed.each)
                .padding(.leading, 24).disabled(!speed.appliesToEach)
            HStack(spacing: 8) {
                Toggle("Apply only between", isOn: $manager.settings.speed.onlyBetween)
                ClockBox(label: "Limit from", time: $manager.settings.speed.from).disabled(!speed.onlyBetween)
                Text("and")
                ClockBox(label: "Limit until", time: $manager.settings.speed.until).disabled(!speed.onlyBetween)
            }
            Hint("A limit set on a single download replaces the “each download” limit. The total limit always applies.")
        }
        .toggleStyle(.checkbox)
        .padding(16)
        .frame(width: 440, alignment: .leading)
    }
}

/// The ticks in this window include the on/off switch in the status bar, so a ticked limit is always one that is in use.
extension SpeedLimits {
    var appliesToTotal: Bool {
        get { isOn && limitsTotal }
        set {
            if newValue {
                if !isOn { limitsEach = false }
                limitsTotal = true
                isOn = true
            } else if limitsEach {
                limitsTotal = false
            } else {
                // Keeps the choice, so "On, using my limits" in the status bar still has a limit to use.
                isOn = false
            }
        }
    }

    var appliesToEach: Bool {
        get { isOn && limitsEach }
        set {
            if newValue {
                if !isOn { limitsTotal = false }
                limitsEach = true
                isOn = true
            } else if limitsTotal {
                limitsEach = false
            } else {
                isOn = false
            }
        }
    }
}

private enum RateUnit: Double, CaseIterable, Identifiable {
    case megabytes = 1_000_000, kilobytes = 1000
    var id: Double { rawValue }
    var title: String { self == .megabytes ? "MB/s" : "KB/s" }
}

/// A number and its unit.
private struct RateField: View {
    private let label: String
    private let unitLabel: String
    @Binding private var bytesPerSecond: Int64
    @State private var unit: RateUnit

    init(_ label: String, unitLabel: String, bytesPerSecond: Binding<Int64>) {
        self.label = label
        self.unitLabel = unitLabel
        self._bytesPerSecond = bytesPerSecond
        self.unit = bytesPerSecond.wrappedValue < 1_000_000 ? .kilobytes : .megabytes
    }

    var body: some View {
        HStack(spacing: 8) {
            NumberBox(label, value: $bytesPerSecond[in: unit], in: unit == .megabytes ? 0.01...100_000 : 1...100_000_000,
                      decimals: 2, width: 64)
            Picker(unitLabel, selection: $unit) { ForEach(RateUnit.allCases) { Text($0.title).tag($0) } }
                .labelsHidden().frame(width: 90)
        }
        // The number stays and its meaning changes, like in any "number and unit" pair.
        .onChange(of: unit) { old, new in
            bytesPerSecond = max(1000, Int64(Double(bytesPerSecond) / old.rawValue * new.rawValue))
        }
    }
}

private extension Int64 {
    subscript(in unit: RateUnit) -> Double {
        get { Double(self) / unit.rawValue }
        set { self = Int64(newValue * unit.rawValue) }
    }
}
