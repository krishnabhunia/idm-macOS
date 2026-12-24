import DownloadCore
import SwiftUI

struct QueueScheduleTab: View {
    @Environment(AppModel.self) private var model
    let queueID: UUID

    var body: some View {
        @Bindable var manager = model.manager
        let queue = manager[queue: queueID]
        let binding = $manager[queue: queueID]
        let hasNoTime = queue.schedule.startsAt == nil && queue.schedule.stopsAt == nil
        VStack(alignment: .leading, spacing: 13) {
            CardBox {
                HStack(spacing: 8) {
                    Toggle("Start at", isOn: binding.schedule.startsAt[isSet: .usualStart])
                    ClockBox(label: "Start time", time: binding.schedule.startsAt[or: .usualStart])
                        .disabled(queue.schedule.startsAt == nil)
                    Toggle("Stop at", isOn: binding.schedule.stopsAt[isSet: .usualStop]).padding(.leading, 14)
                    ClockBox(label: "Stop time", time: binding.schedule.stopsAt[or: .usualStop])
                        .disabled(queue.schedule.stopsAt == nil)
                }
                HStack(spacing: 16) {
                    ForEach(DownloadQueue.weekdays, id: \.day) { weekday in
                        VStack(spacing: 4) {
                            Toggle("", isOn: binding.schedule.days[includes: weekday.day]).labelsHidden()
                                .accessibilityLabel(weekday.name)
                            Text(weekday.name).font(.system(size: 12)).accessibilityHidden(true)
                                .foregroundStyle(hasNoTime ? Color(nsColor: .disabledControlTextColor) : .primary)
                        }
                    }
                }
                .disabled(hasNoTime)
                Toggle("Keep the Mac awake until this queue has run", isOn: binding.keepsAwakeUntilRun)
                    .disabled(queue.schedule.startsAt == nil)
            }
            if let start = queue.schedule.startsAt { WarningBox(sleepWarning(start: start, stop: queue.schedule.stopsAt)) }
            HStack(spacing: 8) {
                Text("If a file fails, try again")
                NumberBox("Retries", value: binding.retries.asDouble, in: 0...1000)
                Text("times")
            }
            HStack(spacing: 8) {
                Text("When the queue is done")
                Picker("When the queue is done", selection: binding.whenDone) {
                    ForEach(FinishAction.allCases, id: \.self) { Text($0.queueTitle).tag($0) }
                }
                .wideMenu().frame(width: 190)
                .onChange(of: queue.whenDone) { _, action in
                    if action == .shutDown { MacSystemServices.askToAllowShutDown() }
                }
            }
            if queue.whenDone != .nothing { Hint("Waits until downloads in other queues have finished too.") }
        }
        .toggleStyle(.checkbox)
    }

    private func sleepWarning(start: ClockTime, stop: ClockTime?) -> String {
        var text = "The app can’t wake your Mac, and closing the lid still puts it to sleep. "
            + "If the Mac is asleep at \(start.text), the queue starts when it wakes"
        if let stop {
            text += ", but only before \(stop.text). Otherwise it waits for the next \(stop < start || start.hour < 6 ? "night" : "day")."
        } else {
            text += "."
        }
        return text
    }
}

private extension ClockTime {
    static let usualStart = ClockTime(1, 0)
    static let usualStop = ClockTime(6, 0)
}

private extension ClockTime? {
    /// Off means there is no time. Switching on starts with `usual`.
    subscript(isSet usual: ClockTime) -> Bool {
        get { self != nil }
        set { self = newValue ? self ?? usual : nil }
    }
}

private extension FinishAction {
    var queueTitle: String {
        switch self {
        case .nothing: "Do nothing"
        case .quit: "Quit this app"
        case .sleep: "Put the Mac to sleep"
        case .shutDown: "Shut down the Mac"
        }
    }
}
