import Foundation
import Observation

/// A download the user has been asked about in "Download file info" but has not confirmed yet.
public struct PendingDownload: Identifiable, Sendable, Hashable {
    public enum Origin: Hashable, Sendable { case typed, browser(String), clipboard, media }
    public var id: UUID
    public var url: URL
    public var origin: Origin
    public var context: RequestContext
    public var fileName: String
    public var categoryID: UUID?
    public var folder: URL
    public var note: String
    public var totalBytes: Int64?
    public var sizeIsEstimate: Bool
    public var canResume: Bool?
    /// Fetched so far while the window is open.
    public var fetchedBytes: Int64
    public var isChecking: Bool
    /// Set when the server could not be asked, for example `.loginRefused`.
    public var problem: DownloadFailure?
    /// An earlier download of the same URL.
    public var duplicateOf: UUID?
    public var media: MediaPlan?
    public init(id: UUID = UUID(), url: URL, origin: Origin = .typed, context: RequestContext = .init(), fileName: String,
                categoryID: UUID? = nil, folder: URL, note: String = "", totalBytes: Int64? = nil, sizeIsEstimate: Bool = false,
                canResume: Bool? = nil, fetchedBytes: Int64 = 0, isChecking: Bool = true, problem: DownloadFailure? = nil,
                duplicateOf: UUID? = nil, media: MediaPlan? = nil) {
        self.id = id; self.url = url; self.origin = origin; self.context = context; self.fileName = fileName
        self.categoryID = categoryID; self.folder = folder; self.note = note; self.totalBytes = totalBytes
        self.sizeIsEstimate = sizeIsEstimate; self.canResume = canResume; self.fetchedBytes = fetchedBytes
        self.isChecking = isChecking; self.problem = problem; self.duplicateOf = duplicateOf; self.media = media
    }
}

public enum StartChoice: Hashable, Sendable {
    case now
    /// Nil: "No queue, I'll start it myself".
    case later(queue: UUID?)
}

/// A row for the batch windows (board B8).
public struct BatchEntry: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var url: URL
    public var fileName: String
    public var categoryID: UUID?
    /// Nil until checked, or when the server does not say.
    public var size: Int64?
    public var isSelected: Bool
    public init(id: UUID = UUID(), url: URL, fileName: String, categoryID: UUID? = nil, size: Int64? = nil, isSelected: Bool = true) {
        self.id = id; self.url = url; self.fileName = fileName; self.categoryID = categoryID; self.size = size; self.isSelected = isSelected
    }
}

public enum BatchStart: Hashable, Sendable { case now, queue(UUID) }

public struct QueueReport: Hashable, Sendable, Identifiable {
    public struct Row: Hashable, Sendable, Identifiable {
        public var id: UUID
        public var fileName: String
        public var failure: DownloadFailure?
        public var tries: Int
        public init(id: UUID, fileName: String, failure: DownloadFailure?, tries: Int) {
            self.id = id; self.fileName = fileName; self.failure = failure; self.tries = tries
        }
    }
    public var id: UUID
    public var queueID: UUID
    public var queueName: String
    public var rows: [Row]
    public var failed: [Row] { rows.filter { $0.failure != nil } }
    public init(id: UUID = UUID(), queueID: UUID, queueName: String, rows: [Row]) {
        self.id = id; self.queueID = queueID; self.queueName = queueName; self.rows = rows
    }
}

public enum RefreshOutcome: Hashable, Sendable {
    /// Same file: the download has been continued with the new URL.
    case continued
    /// Another file: nothing was changed. Ask, then call `restart(_:with:)`.
    case differentFile(newSize: Int64?)
    case failed(DownloadFailure)
}

/// What the user interface should react to.
public enum ManagerEvent: Sendable {
    /// Show "Download file info" (or "Already in your list" first, when `duplicateOf` is set).
    case askAbout(PendingDownload)
    /// Show the status window for this download, if settings say so.
    case started(UUID)
    case finished(UUID)
    case failed(UUID)
    case urlExpired(UUID)
    /// The server wants a user name and password.
    case loginNeeded(UUID)
    /// The file on the server changed: board B6, "Can't resume this file".
    case cannotResume(UUID, newSize: Int64?)
    case queueFinished(QueueReport)
    /// A browser sent a list of links.
    case links(LinkList)
    case openFile(URL)
    case mediaFound(FoundMedia)
}

/// Seconds left before the Mac sleeps, shuts down or the app quits (board B6). Nil when nothing is about to happen.
public struct FinishCountdown: Hashable, Sendable {
    public var action: FinishAction
    public var secondsLeft: Int
    public var reports: [QueueReport]
    public init(action: FinishAction, secondsLeft: Int, reports: [QueueReport]) {
        self.action = action; self.secondsLeft = secondsLeft; self.reports = reports
    }
}

/// The state every window shows, and every action a window can ask for.
///
/// Runs on the main actor. Transfers run elsewhere and report back here.
@MainActor
@Observable
public final class DownloadManager {
    // MARK: State

    /// Every download, newest last. Order inside a queue is `queuePosition`.
    public internal(set) var items: [DownloadItem] = []
    public internal(set) var queues: [DownloadQueue] = [.main]
    public internal(set) var categories: [DownloadCategory]
    public internal(set) var logins: [SiteLogin] = []
    public internal(set) var pending: [PendingDownload] = []
    public internal(set) var foundMedia: [FoundMedia] = []
    /// Live numbers for running downloads.
    public internal(set) var progress: [UUID: TransferProgress] = [:]
    public internal(set) var countdown: FinishCountdown?
    /// Queues whose scheduled run was missed because the Mac was asleep or switched off.
    public internal(set) var missedQueues: [UUID] = []
    /// Change any part of it; the manager saves and applies it.
    public var settings: AppSettings { didSet { if settings != oldValue { settingsChanged(from: oldValue) } } }

    /// Called on the main actor. Set once by the app.
    @ObservationIgnored public var onEvent: ((ManagerEvent) -> Void)?
    /// The download whose "Refresh the URL" window is open. A browser may send its new URL. Set by the app.
    @ObservationIgnored public var awaitsNewURL: UUID?

    @ObservationIgnored let dependencies: Dependencies

    // MARK: Working state, not shown and not saved

    /// One entry for each transfer that has not ended yet, also for downloads the user is still being asked about.
    @ObservationIgnored var runs: [UUID: Run] = [:]
    /// Queued files the user started by hand: they do not wait for their turn.
    @ObservationIgnored var startsNow: Set<UUID> = []
    /// Failed tries in a row.
    @ObservationIgnored var failedTries: [UUID: Int] = [:]
    /// Downloads that go on after a relaunch or with other settings. Their status window is not opened again.
    @ObservationIgnored var continuing: Set<UUID> = []
    /// Logins typed by the user. Kept in memory until the server accepts them, then saved when asked.
    @ObservationIgnored var typedLogins: [UUID: TypedLogin] = [:]
    /// Downloads whose name was only guessed from the URL, so the server may still give a better one.
    @ObservationIgnored var guessedNames: Set<UUID> = []
    @ObservationIgnored var pendingCheckpoints: [UUID: TransferCheckpoint] = [:]
    /// The latest check of each pending download. Answers to earlier ones are ignored.
    @ObservationIgnored var checks: [UUID: UUID] = [:]
    /// New download to the finished one it replaces. Saved, because the old file goes only when the new one is complete.
    @ObservationIgnored var replacements: [UUID: UUID] = [:]
    /// Where unfinished data has to go before its download can run on, because the disk it is on is full.
    @ObservationIgnored var newPartsFolders: [UUID: URL] = [:]
    @ObservationIgnored var mediaReports: [UUID: MediaReport] = [:]
    @ObservationIgnored var inspections: [URL: Task<FoundMedia?, Never>] = [:]
    @ObservationIgnored var queueRuns: [UUID: QueueRun] = [:]
    /// Reports and the action of finished queues, until downloads in other queues have finished too.
    @ObservationIgnored var heldReports: [QueueReport] = []
    @ObservationIgnored var heldAction = FinishAction.nothing
    /// The last download ended while a question was open.
    @ObservationIgnored var finishWaitsForAnswer = false
    @ObservationIgnored var lastTick: Date
    @ObservationIgnored var keepsAwake = false
    @ObservationIgnored var appliedLimits = AppliedLimits()
    @ObservationIgnored var limitsTask: Task<Void, Never>?
    @ObservationIgnored var saveTask: Task<Void, Never>?
    @ObservationIgnored let store: StateStore
    @ObservationIgnored let mover = FileMover()
    @ObservationIgnored var hasStarted = false
    /// Nothing starts before the saved state is there, nor while quitting.
    @ObservationIgnored var isLoading = false
    @ObservationIgnored var isShuttingDown = false
    @ObservationIgnored var offerTimeout = Duration.seconds(8)

    /// Everything the manager needs from outside, so tests can replace it.
    public struct Dependencies: Sendable {
        public var folder: URL
        public var downloadsFolder: URL
        public var transfer: any Transferring
        public var media: any MediaFetching
        public var limiter: any SpeedLimiting
        public var credentials: any CredentialStore
        public var system: any SystemServices
        public var now: @Sendable () -> Date
        public var calendar: Calendar
        public init(folder: URL, downloadsFolder: URL, transfer: any Transferring, media: any MediaFetching,
                    limiter: any SpeedLimiting, credentials: any CredentialStore, system: any SystemServices,
                    now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .autoupdatingCurrent) {
            self.folder = folder; self.downloadsFolder = downloadsFolder; self.transfer = transfer; self.media = media
            self.limiter = limiter; self.credentials = credentials; self.system = system; self.now = now; self.calendar = calendar
        }
    }

    public init(_ dependencies: Dependencies) {
        self.dependencies = dependencies
        self.store = StateStore(folder: dependencies.folder)
        self.lastTick = dependencies.now()
        self.settings = AppSettings()
        self.categories = DownloadCategory.defaults(downloads: dependencies.downloadsFolder)
    }

    // MARK: Totals for the status bar

    public var totalBytesPerSecond: Double { progress.values.reduce(0) { $0 + $1.bytesPerSecond } }
    public var activeCount: Int { items.count { $0.state.isActive } }
    /// Also counts files that wait for their queue to start.
    public var waitingCount: Int {
        items.count { item in
            switch item.state {
            case .waiting, .retrying: true
            case .notStarted: item.queueID != nil
            case .paused: item.queueID.flatMap(queue).map { !$0.isRunning && $0.schedule.startsAt != nil } ?? false
            default: false
            }
        }
    }
    public var failedCount: Int { items.count { $0.state.isFailed } }
    public func item(_ id: UUID) -> DownloadItem? { items.first { $0.id == id } }
    public func queue(_ id: UUID) -> DownloadQueue? { queues.first { $0.id == id } }
    public func category(_ id: UUID?) -> DownloadCategory? { categories.first { $0.id == id } }
    public func items(inQueue id: UUID) -> [DownloadItem] {
        items.filter { $0.queueID == id }.sorted { $0.queuePosition < $1.queuePosition }
    }
    /// Nil when the speed is unknown or zero.
    public func secondsLeft(_ id: UUID) -> Double? {
        guard let progress = progress[id], let total = progress.total ?? item(id)?.totalBytes, progress.bytesPerSecond > 0 else { return nil }
        return Double(max(0, total - progress.received)) / progress.bytesPerSecond
    }

    // MARK: Shared by the extensions

    var now: Date { dependencies.now() }

    func emit(_ event: ManagerEvent) { onEvent?(event) }

    func change(_ id: UUID, _ body: (inout DownloadItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        body(&items[index])
    }

    func changePending(_ id: UUID, _ body: (inout PendingDownload) -> Void) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        body(&pending[index])
    }

    func changeQueue(_ id: UUID, _ body: (inout DownloadQueue) -> Void) {
        guard let index = queues.firstIndex(where: { $0.id == id }) else { return }
        body(&queues[index])
    }

    /// Every action ends here: starts what may start, and brings limits, sleep and the saved state up to date.
    func changed() {
        startWaiting()
        if !isBusy { if finishWaitsForAnswer { startFinishAction() } else { forgetHeldActions() } }
        applyLimits()
        updateKeepsAwake()
        scheduleSave()
    }

    private func settingsChanged(from old: AppSettings) {
        if settings.whenAllFinish != old.whenAllFinish, let reports = countdown?.reports {
            // What the finished queues asked for still counts.
            let action = reports.compactMap { queue($0.queueID)?.whenDone }.reduce(settings.whenAllFinish) { $0.orStronger($1) }
            if action == .nothing { countdown = nil } else { countdown?.action = action }
        }
        changed()
    }
}
