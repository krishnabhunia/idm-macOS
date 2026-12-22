import AppKit
import SwiftUI

/// The toolbar buttons of board B1.
enum ToolbarButton: String, CaseIterable {
    case addURL, resume, pause, pauseAll, remove, clearFinished, scheduler, startQueue, stopQueue
    case batch, mediaFound, speedLimit, settings

    var id: NSToolbarItem.Identifier { .init(rawValue) }

    var title: String {
        switch self {
        case .addURL: "Add URL"
        case .resume: "Resume"
        case .pause: "Pause"
        case .pauseAll: "Pause all"
        case .remove: "Remove…"
        case .clearFinished: "Clear finished"
        case .scheduler: "Scheduler"
        case .startQueue: "Start queue"
        case .stopQueue: "Stop queue"
        case .batch: "Batch"
        case .mediaFound: "Media found"
        case .speedLimit: "Speed limit"
        case .settings: "Settings"
        }
    }

    /// SF Symbol name.
    var symbol: String {
        switch self {
        case .addURL: "plus"
        case .resume: "play"
        case .pause: "pause"
        case .pauseAll: "square.on.square"
        case .remove: "trash"
        case .clearFinished: "text.badge.checkmark"
        case .scheduler: "clock"
        case .startQueue: "text.line.first.and.arrowtriangle.forward"
        case .stopQueue: "text.badge.xmark"
        case .batch: "line.3.horizontal"
        case .mediaFound: "play.rectangle"
        case .speedLimit: "gauge.with.needle"
        case .settings: "gearshape"
        }
    }

    var color: Color {
        switch self {
        case .addURL, .resume, .startQueue: Theme.go
        case .pause, .pauseAll, .stopQueue: Theme.halt
        case .remove, .clearFinished: Theme.remove
        case .scheduler, .batch, .mediaFound, .speedLimit: Theme.tool
        case .settings: Theme.secondaryText
        }
    }

    /// The order on the board, with a gap between the groups.
    static let groups: [[ToolbarButton]] = [
        [.addURL, .resume, .pause, .pauseAll], [.remove, .clearFinished],
        [.scheduler, .startQueue, .stopQueue], [.batch, .mediaFound, .speedLimit, .settings],
    ]
}
