import Observation

/// Runs a closure now, and again after anything it read has changed. Stops when released.
@MainActor
final class StateObserver {
    private let update: @MainActor () -> Void

    init(_ update: @escaping @MainActor () -> Void) {
        self.update = update
        run()
    }

    private func run() {
        // `onChange` fires once, just before the change. The task runs after it, and joins changes made together.
        withObservationTracking { update() } onChange: { [weak self] in
            Task { @MainActor in self?.run() }
        }
    }
}
