import Foundation
@testable import DownloadCore
@testable import MacDownloadManager

/// The files, queues and numbers shown on the boards.
@MainActor
enum Samples {
    static let ubuntu = UUID(), blender = UUID(), lecture7 = UUID(), dataset = UUID(), wiki = UUID(), sensors = UUID()
    static let recordings = UUID(), annualReport = UUID(), quartet = UUID()
    // Only in the windows, not in the list on board B1.
    static let lecture8 = UUID(), scans = UUID(), tiles = UUID()
    static let night = UUID()
    static let pendingFile = UUID(), pendingDuplicate = UUID(), pendingScans = UUID()

    static let report = QueueReport(queueID: night, queueName: "Night queue", rows: [
        .init(id: recordings, fileName: "field-recordings.zip", failure: nil, tries: 1),
        .init(id: sensors, fileName: "sensor-logs-2025.zip", failure: .loginRefused(realm: nil), tries: 10),
        .init(id: UUID(), fileName: "old-survey.zip", failure: .notFound, tries: 1),
    ])

    static func emptyModel() -> AppModel {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mifdm-samples-\(UUID())", isDirectory: true)
        return AppModel(manager: DownloadManager(.init(
            folder: folder, downloadsFolder: downloads, transfer: IdleTransfer(), media: IdleMedia(), limiter: NoLimiter(),
            credentials: MemoryCredentialStore(), system: IdleSystem())), browsers: BrowserConnections())
    }

    static func model(withFilesForWindows: Bool = true) -> AppModel {
        let model = emptyModel(), manager = model.manager
        manager.queues = [
            .main,
            DownloadQueue(id: night, name: "Night queue", schedule: .init(startsAt: .init(1, 0), stopsAt: .init(6, 0)),
                          whenDone: .sleep, keepsAwakeUntilRun: true),
        ]
        manager.items = list + (withFilesForWindows ? extras : [])
        manager.progress = [
            ubuntu: progress(3_970_000_000, of: 6_200_000_000, rate: 11_800_000),
            blender: progress(128_000_000, of: 412_000_000, rate: 6_400_000),
            lecture7: progress(1_620_000_000, of: 1_840_000_000, rate: 3_100_000),
        ]
        guard withFilesForWindows else { return model }
        manager.progress[lecture8] = progress(745_000_000, of: 1_900_000_000, rate: 4_200_000, connections: 0)
        manager.progress[scans] = progress(1_200_000_000, of: 2_600_000_000, rate: 5_000_000, connections: 1)
        manager.pending = [
            PendingDownload(id: pendingFile, url: url("https://data.example.org/surveys/2026/survey-part-1.zip"), origin: .browser("Chrome"),
                            fileName: "survey-part-1.zip", categoryID: category(1), folder: folder("Compressed"),
                            totalBytes: 1_120_000_000, canResume: true, fetchedBytes: 86_000_000, isChecking: false),
            PendingDownload(id: pendingDuplicate, url: url("https://example.org/reports/annual-report-2026.pdf"),
                            fileName: "annual-report-2026.pdf", categoryID: category(2), folder: folder("Documents"),
                            totalBytes: 8_400_000, canResume: true, isChecking: false, duplicateOf: annualReport),
            PendingDownload(id: pendingScans, url: url("https://scans.example.net/field-scans.tif"), fileName: "field-scans.tif",
                            folder: downloads, totalBytes: 2_600_000_000, canResume: false, isChecking: false),
        ]
        manager.logins = [
            SiteLogin(pattern: "files.example.org", userName: "reader"),
            SiteLogin(pattern: "files.example.org/staff/*", userName: "k.editor"),
            SiteLogin(pattern: "*.archive.example.edu", userName: "library-42"),
        ]
        manager.settings.serverRules = [
            ServerRule(host: "releases.ubuntu.com", connections: 8), ServerRule(host: "*.example.org", connections: 4),
            ServerRule(host: "files.example.edu", connections: 1),
        ]
        manager.foundMedia = media
        manager.countdown = FinishCountdown(action: .sleep, secondsLeft: 45, reports: [
            QueueReport(queueID: night, queueName: "Night queue",
                        rows: [.init(id: recordings, fileName: "field-recordings.zip", failure: nil, tries: 1)]),
        ])
        return model
    }

    // MARK: Files

    private static let downloads = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    private static func folder(_ name: String) -> URL { downloads.appendingPathComponent(name, isDirectory: true) }
    private nonisolated static func url(_ text: String) -> URL { URL(string: text)! }
    private static func category(_ number: Int) -> UUID { DownloadCategory.defaults(downloads: downloads)[number - 1].id }

    private static func day(_ daysAgo: Int, _ hour: Int, _ minute: Int) -> Date {
        let day = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date())!
        return Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
    }

    private static func item(_ id: UUID, _ address: String, _ category: (Int, String)?, _ state: DownloadState, _ total: Int64,
                             received: Int64 = 0, queue: UUID? = nil, position: Int = 0, lastTry: Date?) -> DownloadItem {
        let source = url(address)
        return DownloadItem(
            id: id, url: source, fileName: source.lastPathComponent, folder: category.map { folder($0.1) } ?? downloads,
            categoryID: category.map { self.category($0.0) }, state: state, totalBytes: total, receivedBytes: received, canResume: true,
            context: RequestContext(sourcePage: source.deletingLastPathComponent()), queueID: queue, queuePosition: position,
            dateAdded: day(0, 16, 12), lastTry: lastTry, dateFinished: state.isFinished ? lastTry : nil, activeSeconds: 64)
    }

    private static let list: [DownloadItem] = [
        item(ubuntu, "https://releases.ubuntu.com/26.04/ubuntu-26.04-desktop-amd64.iso", (4, "Programs"), .downloading, 6_200_000_000,
             received: 3_970_000_000, queue: DownloadQueue.mainID, position: 0, lastTry: day(0, 18, 2)),
        item(blender, "https://download.blender.org/release/blender-5.0-macos-arm64.dmg", (4, "Programs"), .downloading, 412_000_000,
             received: 128_000_000, queue: DownloadQueue.mainID, position: 1, lastTry: day(0, 18, 11)),
        item(lecture7, "https://lectures.example.edu/lecture-07-transformers.mp4", (5, "Video"), .downloading, 1_840_000_000,
             received: 1_620_000_000, queue: DownloadQueue.mainID, position: 2, lastTry: day(0, 17, 58)),
        item(dataset, "https://data.example.org/releases/dataset-archive.tar.gz", (1, "Compressed"), .urlExpired, 3_200_000_000,
             received: 1_500_000_000, lastTry: day(0, 16, 40)),
        item(wiki, "https://dumps.example.org/enwiki-articles.xml.bz2", (1, "Compressed"), .paused, 24_600_000_000,
             received: 2_960_000_000, lastTry: day(1, 23, 15)),
        item(sensors, "https://files.example.org/sensor-logs-2025.zip", (1, "Compressed"), .failed(.loginRefused(realm: "Staff")),
             1_300_000_000, lastTry: day(0, 15, 47)),
        item(recordings, "https://files.example.org/field-recordings.zip", (1, "Compressed"), .notStarted, 780_000_000,
             queue: night, lastTry: nil),
        item(annualReport, "https://example.org/reports/annual-report-2026.pdf", (2, "Documents"), .finished, 8_400_000,
             received: 8_400_000, lastTry: day(0, 11, 26)),
        item(quartet, "https://music.example.org/live-set-quartet.flac", (3, "Music"), .finished, 318_000_000,
             received: 318_000_000, lastTry: day(1, 20, 3)),
    ]

    private static var extras: [DownloadItem] {
        var lecture = item(lecture8, "https://lectures.example.edu/lecture-08-attention.mp4", (5, "Video"), .downloading, 1_900_000_000,
                           received: 745_000_000, lastTry: day(0, 18, 0))
        lecture.sizeIsEstimate = true
        lecture.media = MediaPlan(source: .hls(video: url("https://lectures.example.edu/08/1080p.m3u8"), audio: nil), container: "mp4",
                                  videoPieces: 540, videoPiecesDone: 212, audioPieces: 540, audioPiecesDone: 212)
        var scan = item(scans, "https://scans.example.net/field-scans.tif", nil, .downloading, 2_600_000_000,
                        received: 1_200_000_000, lastTry: day(0, 18, 5))
        scan.canResume = false
        let tile = item(tiles, "https://maps.example.org/map-tiles.zip", (1, "Compressed"),
                        .failed(.diskFull(needed: 780_000_000, available: 310_000_000)), 1_400_000_000,
                        received: 620_000_000, lastTry: day(0, 17, 30))
        return [lecture, scan, tile]
    }

    private static func progress(_ received: Int64, of total: Int64, rate: Double, connections count: Int = 8) -> TransferProgress {
        let part = count > 0 ? total / Int64(count) : 0
        let connections = (0..<count).map { number in
            ConnectionProgress(id: number + 1, received: received / Int64(count) - Int64(number) * part / 40, length: part,
                               bytesPerSecond: rate / Double(count), phase: .receiving)
        }
        return TransferProgress(received: received, total: total, bytesPerSecond: rate, connections: connections)
    }

    private static let media: [FoundMedia] = {
        func variant(_ label: String, _ container: String, _ size: Int64, estimate: Bool) -> MediaVariant {
            MediaVariant(id: label, label: label, container: container, size: size, sizeIsEstimate: estimate,
                         source: .file(url("https://lectures.example.edu/media")))
        }
        return [
            FoundMedia(title: "Lecture 8: How attention works", variants: [
                variant("1080p MP4", "mp4", 1_900_000_000, estimate: true), variant("720p MP4", "mp4", 910_000_000, estimate: true),
                variant("Audio M4A", "m4a", 96_000_000, estimate: true),
            ]),
            FoundMedia(title: "Field recording, dawn chorus", isAudio: true, variants: [
                variant("256 kbps", "mp3", 48_000_000, estimate: false), variant("128 kbps", "mp3", 24_000_000, estimate: false),
            ]),
            FoundMedia(title: "Members’ film night", problem: .protected),
            FoundMedia(title: "Campus radio", isAudio: true, problem: .live),
            FoundMedia(title: "Archive clip 1998", problem: .unsupported),
        ]
    }()

    static let links = LinkList(page: URL(string: "https://data.example.org/surveys"), links: [
        .init(url: url("https://data.example.org/survey-part-1.zip")), .init(url: url("https://data.example.org/survey-part-2.zip")),
        .init(url: url("https://data.example.org/survey-part-3.zip")), .init(url: url("https://data.example.org/survey-codebook.pdf")),
        .init(url: url("https://data.example.org/index.html")),
    ])
}

// MARK: Parts that do nothing

private struct IdleTransfer: Transferring {
    func probe(_ request: TransferRequest) async throws -> ProbeResult { throw DownloadFailure.noConnection }
    func run(_ request: TransferRequest, onEvent: @escaping @Sendable (TransferEvent) -> Void) async throws -> TransferCheckpoint {
        throw CancellationError()
    }
}

private struct IdleMedia: MediaFetching {
    func inspect(_ url: URL, title: String, page: URL?, context: RequestContext) async throws -> FoundMedia {
        throw DownloadFailure.noConnection
    }
    func run(_ request: MediaRequest, onEvent: @escaping @Sendable (MediaEvent) -> Void) async throws -> URL { throw CancellationError() }
}

private struct NoLimiter: SpeedLimiting {
    func acquire(_ bytes: Int, for id: UUID) async throws {}
    func setTotal(_ bytesPerSecond: Int64?) async {}
    func setLimit(_ bytesPerSecond: Int64?, for id: UUID) async {}
}

@MainActor
private final class IdleSystem: SystemServices {
    func setKeepsAwake(_ awake: Bool) {}
    func sleepNow() throws {}
    func shutDown() throws {}
    func quit() {}
    func markAsDownloaded(_ file: URL, from source: URL, page: URL?) {}
    func moveToTrash(_ file: URL) throws {}
    func open(_ file: URL) {}
    func freeSpace(at folder: URL) -> Int64? { 310_000_000 }
}
