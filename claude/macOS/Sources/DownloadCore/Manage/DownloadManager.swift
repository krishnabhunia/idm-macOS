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

    @ObservationIgnored let dependencies: Dependencies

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
                    now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .current) {
            self.folder = folder; self.downloadsFolder = downloadsFolder; self.transfer = transfer; self.media = media
            self.limiter = limiter; self.credentials = credentials; self.system = system; self.now = now; self.calendar = calendar
        }
    }

    public init(_ dependencies: Dependencies) {
        self.dependencies = dependencies
        self.settings = AppSettings()
        self.categories = DownloadCategory.defaults(downloads: dependencies.downloadsFolder)
    }

    /// Loads saved state and continues what was running when the app last quit. Call once.
    public func start() async { todo() }
    /// Pauses transfers and saves. Call before quitting.
    public func shutdown() async { todo() }
    /// Runs the scheduler, retries, speed-limit hours and countdowns. The app calls it once a second; tests call it by hand.
    public func tick() { todo() }

    // MARK: Totals for the status bar

    public var totalBytesPerSecond: Double { todo() }
    public var activeCount: Int { todo() }
    public var waitingCount: Int { todo() }
    public var failedCount: Int { todo() }
    public func item(_ id: UUID) -> DownloadItem? { items.first { $0.id == id } }
    public func queue(_ id: UUID) -> DownloadQueue? { queues.first { $0.id == id } }
    public func category(_ id: UUID?) -> DownloadCategory? { categories.first { $0.id == id } }
    public func items(inQueue id: UUID) -> [DownloadItem] { todo() }
    /// Nil when the speed is unknown or zero.
    public func secondsLeft(_ id: UUID) -> Double? { todo() }

    // MARK: Adding

    /// Checks the URL and calls `onEvent(.askAbout)`, or adds it straight away when settings say not to ask.
    @discardableResult
    public func propose(_ url: URL, origin: PendingDownload.Origin = .typed, context: RequestContext = .init(),
                        suggestedName: String? = nil, login: Credential? = nil, savesLogin: Bool = false) async -> PendingDownload { todo() }
    /// Tries again after the user typed a login into "Add URL" or the login window.
    public func retryCheck(_ pendingID: UUID, login: Credential?, savesLogin: Bool) async { todo() }
    /// The user pressed "Start download" or "Download later". Returns the new download, or nil when it was dropped.
    /// `remembersFolder` makes `pending.folder` the folder of its category.
    @discardableResult
    public func confirm(_ pending: PendingDownload, start: StartChoice, remembersFolder: Bool = false) async -> UUID? { todo() }
    /// The user cancelled. Deletes what was already fetched.
    public func discard(_ pendingID: UUID) { todo() }
    /// Applies a choice from "Already in your list". Returns the changed pending download, or nil when nothing more is needed.
    public func resolveDuplicate(_ pendingID: UUID, choice: DuplicateChoice, always: Bool) -> PendingDownload? { todo() }
    /// File name and category for a URL, before the server has been asked.
    public func batchEntry(for url: URL, isSelected: Bool = true) -> BatchEntry { todo() }
    /// Fills in sizes for the batch window. Unknown sizes stay nil.
    public func sizes(for entries: [BatchEntry], context: RequestContext) async -> [UUID: Int64] { todo() }
    /// Adds the selected entries. A nil folder means each category's own folder.
    @discardableResult
    public func addBatch(_ entries: [BatchEntry], folder: URL?, categoryID: UUID?, start: BatchStart, context: RequestContext = .init()) -> [UUID] { todo() }

    // MARK: Actions on downloads

    public func resume(_ ids: Set<UUID>) { todo() }
    public func pause(_ ids: Set<UUID>) { todo() }
    public func pauseAll() { todo() }
    /// Bytes that pausing these downloads would throw away, because their servers cannot resume.
    public func bytesLostByPausing(_ ids: Set<UUID>) -> Int64 { todo() }
    /// Deletes what was fetched and begins again, with a new URL when one is given.
    public func restart(_ id: UUID, with newURL: URL? = nil) { todo() }
    /// Unfinished data is always deleted. The finished file is moved to the Trash only when asked.
    public func remove(_ ids: Set<UUID>, movesFilesToTrash: Bool) { todo() }
    /// Takes finished downloads off the list. Files stay on the Mac.
    public func clearFinished() { todo() }
    public func refreshURL(_ id: UUID, with newURL: URL, context: RequestContext? = nil) async -> RefreshOutcome { todo() }
    /// Answers `.loginNeeded` and tries again.
    public func provideLogin(_ credential: Credential, for id: UUID, saves: Bool) { todo() }
    public func setSpeedLimit(_ bytesPerSecond: Int64?, keepsAfterPause: Bool, for id: UUID) { todo() }
    public func setConnections(_ count: Int?, for id: UUID) { todo() }
    public func setCompletion(_ options: CompletionOptions, for id: UUID) { todo() }
    /// Changes the note, and the URL of a download that is not running (Get Info).
    public func edit(_ id: UUID, url: URL, note: String) { todo() }
    /// Used when the disk is full.
    public func changeFolder(_ id: UUID, to folder: URL) throws { todo() }

    // MARK: Queues

    @discardableResult public func addQueue(named name: String) -> UUID { todo() }
    /// Saves any change made in the scheduler window.
    public func update(_ queue: DownloadQueue) { todo() }
    /// Its files stay in the list, without a queue. The main queue cannot be deleted.
    public func deleteQueue(_ id: UUID) { todo() }
    public func startQueue(_ id: UUID) { todo() }
    public func stopQueue(_ id: UUID) { todo() }
    /// A nil queue takes the files out of their queue.
    public func move(_ ids: Set<UUID>, toQueue id: UUID?) { todo() }
    public func reorder(queue id: UUID, itemIDs: [UUID]) { todo() }
    /// The next scheduled start over all queues.
    public var nextScheduledRun: (queue: DownloadQueue, date: Date)? { todo() }
    public func nextRun(of id: UUID) -> Date? { todo() }
    public func runMissedQueue(_ id: UUID) { todo() }
    public func dismissMissedQueue(_ id: UUID) { todo() }
    public func retryFailed(_ report: QueueReport) { todo() }

    // MARK: When everything has finished

    public func performFinishActionNow() { todo() }
    public func cancelFinishAction() { todo() }

    // MARK: Categories, logins

    public func save(_ category: DownloadCategory) { todo() }
    public func deleteCategory(_ id: UUID) { todo() }
    public func save(_ login: SiteLogin, password: String?) throws { todo() }
    public func deleteLogin(_ id: UUID) throws { todo() }

    // MARK: Speed limit

    public enum LimitStatus: Hashable, Sendable {
        case off
        /// Limits apply now. `until` is set when they apply only between two times.
        case on(total: Int64?, each: Int64?, until: ClockTime?)
        /// Switched on, but outside its hours.
        case startsAt(ClockTime)
    }
    public var limitStatus: LimitStatus { todo() }

    // MARK: Browser and media

    public var captureRules: CaptureRules { todo() }
    /// Decides about a download the browser offers. Answers within 8 seconds: browsers hold a download for 15 at most.
    /// Returns nil when the app took it, else why the browser should keep it.
    public func offer(_ download: CapturedDownload, browser: String) async -> DeclineReason? { todo() }
    /// Looks at a video or audio a browser found and adds it to `foundMedia`.
    public func report(_ media: MediaReport) async -> FoundMedia? { todo() }
    public func proposeMedia(_ mediaID: UUID, variantID: String) async { todo() }
    public func clearFoundMedia() { todo() }

    private func settingsChanged(from old: AppSettings) {}
}

func todo(_ name: String = #function) -> Never { fatalError("Not written yet: \(name)") }
