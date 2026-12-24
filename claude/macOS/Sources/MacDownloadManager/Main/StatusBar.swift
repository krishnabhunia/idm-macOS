import DownloadCore
import SwiftUI

/// The bar at the bottom of the main window (boards B1 and B12).
struct StatusBar: View {
    @Environment(AppModel.self) private var model

    private var manager: DownloadManager { model.manager }

    var body: some View {
        // On two lines when the window is too narrow for one.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 24) {
                numbers
                menus
                Spacer(minLength: 0)
                queueNews
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 24) {
                    numbers
                    Spacer(minLength: 0)
                    queueNews
                }
                HStack(spacing: 24) { menus }
            }
        }
        .frame(maxWidth: .infinity)
        .monospacedDigit()
        .lineLimit(1)
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(.bar)
    }

    @ViewBuilder private var numbers: some View {
        Text("\(Format.speed(manager.totalBytesPerSecond)) total").fontWeight(.semibold)
        Text(manager.items.isEmpty ? "No downloads yet"
             : MainText.counts(active: manager.activeCount, waiting: manager.waitingCount, failed: manager.failedCount))
    }

    @ViewBuilder private var menus: some View {
        speedLimitMenu
        whenAllFinishMenu
    }

    private var speedLimitMenu: some View {
        StatusMenu("Speed limit: \(MainText.speedLimit(manager.limitStatus))") {
            Toggle("Off", isOn: Binding { !manager.settings.speed.isOn } set: { _ in manager.settings.speed.isOn = false })
            Toggle("On, using my limits", isOn: Binding { manager.settings.speed.isOn } set: { _ in manager.settings.speed.isOn = true })
            Divider()
            Button("Speed limit settings…") { model.open(.speedLimit) }
        }
    }

    private var whenAllFinishMenu: some View {
        StatusMenu("When all downloads finish: \(MainText.finishAction(manager.settings.whenAllFinish))") {
            ForEach(FinishAction.allCases, id: \.self) { action in
                Toggle(MainText.finishAction(action).capitalizedFirst, isOn: Binding {
                    manager.settings.whenAllFinish == action
                } set: { _ in
                    manager.settings.whenAllFinish = action
                    if action == .shutDown { MacSystemServices.askToAllowShutDown() }
                })
            }
        }
    }

    /// A missed queue, else the next scheduled one.
    @ViewBuilder private var queueNews: some View {
        if let queue = manager.missedQueues.compactMap({ manager.queue($0) }).first {
            StatusMenu("\(queue.name) missed, Mac was asleep") {
                Button("Run \(queue.name) now") { manager.runMissedQueue(queue.id) }
                Button(MainText.wait(until: manager.nextRun(of: queue.id), now: Date(), calendar: .current)) {
                    manager.dismissMissedQueue(queue.id)
                }
            }
            .foregroundStyle(Theme.warning)
        } else if let next = manager.nextScheduledRun {
            Text(MainText.nextRun(next.queue.name, at: next.date, now: Date(), calendar: .current))
        }
    }
}

/// Text with a small arrow that opens a menu.
private struct StatusMenu<Items: View>: View {
    let title: String
    let items: Items

    init(_ title: String, @ViewBuilder items: () -> Items) {
        self.title = title
        self.items = items()
    }

    var body: some View {
        Menu { items } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(title)
    }
}
