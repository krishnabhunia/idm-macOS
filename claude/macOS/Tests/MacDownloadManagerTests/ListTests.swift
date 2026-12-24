import DownloadCore
import Foundation
import Testing
@testable import MacDownloadManager

private let folder = URL(filePath: "/Users/me/Downloads/Compressed")

private func file(_ name: String = "a.zip", _ state: DownloadState = .notStarted, category: UUID? = nil, queue: UUID? = nil,
                  position: Int = 0, total: Int64? = 1000, received: Int64 = 0) -> DownloadItem {
    DownloadItem(url: URL(string: "https://files.example.org/\(name)")!, fileName: name, folder: folder, categoryID: category,
                 state: state, totalBytes: total, receivedBytes: received, queueID: queue, queuePosition: position)
}

@Suite struct SidebarTests {
    let music = UUID(), night = UUID()

    var items: [DownloadItem] {
        [
            file("one.zip", .downloading, queue: DownloadQueue.mainID),
            file("two.flac", .notStarted, category: music, queue: night, position: 2),
            file("three.flac", .paused, category: music, queue: night, position: 1),
            file("four.zip", .finished, queue: night),
        ]
    }

    @Test func countsFilesInEachGroup() {
        func count(_ item: SidebarItem) -> Int { items.count(where: item.contains) }
        #expect(count(.all) == 4)
        #expect(count(.category(music)) == 2)
        #expect(count(.unfinished) == 3)
        #expect(count(.finished) == 1)
        #expect(count(.queues) == 3)
        #expect(count(.queue(DownloadQueue.mainID)) == 1)
        #expect(count(.queue(night)) == 2, "finished files have left their queue")
    }

    @Test func aQueueIsShownInItsOwnOrder() {
        #expect(SidebarItem.queue(night).files(in: items, matching: "").map(\.fileName) == ["three.flac", "two.flac"])
        #expect(SidebarItem.all.files(in: items, matching: "").map(\.fileName) == items.map(\.fileName))
    }

    @Test func searchLooksForEveryWordInNameNoteAndServer() {
        var noted = file("report.pdf")
        noted.note = "Annual figures"
        let all = items + [noted]
        #expect(SidebarItem.all.files(in: all, matching: "FLAC").count == 2)
        #expect(SidebarItem.all.files(in: all, matching: "report annual").map(\.fileName) == ["report.pdf"])
        #expect(SidebarItem.all.files(in: all, matching: "files.example").count == 5)
        #expect(SidebarItem.finished.files(in: all, matching: "flac").isEmpty)
    }
}

@Suite struct RowTests {
    @Test func statusWords() {
        let night = DownloadQueue(name: "Night queue", schedule: .init(startsAt: .init(1, 0)))
        func status(_ item: DownloadItem, _ queue: DownloadQueue? = nil) -> DownloadRow.Status { DownloadRow.status(of: item, queue: queue) }
        #expect(status(file("a", .downloading)) == .downloading)
        #expect(status(file("a", .paused, received: 129)) == .plain("Paused, 12%"))
        #expect(status(file("a", .paused, total: nil)) == .plain("Paused"))
        #expect(status(file("a", .notStarted), night) == .plain("Starts 01:00"))
        #expect(status(file("a", .paused, received: 129), night) == .plain("Starts 01:00"), "a queue starts its paused files too")
        #expect(status(file("a", .paused, received: 129), .main) == .plain("Paused, 12%"))
        #expect(status(file("a", .notStarted)) == .plain("Not started"))
        #expect(status(file("a", .waiting), .main) == .plain("Waiting"))
        #expect(status(file("a", .urlExpired)) == .problem("URL expired"))
        #expect(status(file("a", .failed(.loginRefused(realm: nil)))) == .problem("Failed: login refused"))
        #expect(status(file("a", .finished)) == .plain("Finished"))
    }

    @Test func queueNamesAreShortInTheirColumn() {
        #expect(DownloadRow.shortName("Night queue") == "Night")
        #expect(DownloadRow.shortName("Lectures") == "Lectures")
        #expect(DownloadRow(file("a", .paused), queue: .main, category: nil).queueName == "Main")
        #expect(DownloadRow(file("a", .finished), queue: .main, category: nil).queueName == "")
    }

    @Test func draggingRowsKeepsTheirOrder() {
        let ids = (0..<5).map { _ in UUID() }
        func order(moving: [Int], to index: Int) -> [Int] {
            DownloadRow.reordered(ids, moving: Set(moving.map { ids[$0] }), to: index).map { ids.firstIndex(of: $0)! }
        }
        #expect(order(moving: [4], to: 0) == [4, 0, 1, 2, 3])
        #expect(order(moving: [0], to: 5) == [1, 2, 3, 4, 0])
        #expect(order(moving: [0, 3], to: 2) == [1, 0, 3, 2, 4])
        #expect(order(moving: [2], to: 2) == [0, 1, 2, 3, 4])
    }

    @Test func liveNumbersWinOverStoredOnes() {
        let item = file("a", .downloading, received: 100)
        #expect(item.fraction(live: nil) == 0.1)
        #expect(item.fraction(live: TransferProgress(received: 500, total: 1000)) == 0.5)
        #expect(file("a", .downloading, total: nil).fraction(live: TransferProgress(received: 500, total: nil)) == nil)
    }
}

@Suite struct StatusBarTests {
    @Test func counts() {
        #expect(MainText.counts(active: 3, waiting: 1, failed: 1) == "3 active, 1 waiting, 1 failed")
        #expect(MainText.counts(active: 0, waiting: 0, failed: 2) == "2 failed")
        #expect(MainText.counts(active: 0, waiting: 0, failed: 0) == "No active downloads")
    }

    @Test func speedLimit() {
        #expect(MainText.speedLimit(.off) == "off")
        #expect(MainText.speedLimit(.on(total: 10_000_000, each: nil, until: .init(18, 0))) == "10 MB/s until 18:00")
        #expect(MainText.speedLimit(.on(total: 10_000_000, each: 5_000_000, until: nil)) == "10 MB/s, 5 MB/s each")
        #expect(MainText.speedLimit(.on(total: nil, each: nil, until: nil)) == "no limit set")
        #expect(MainText.speedLimit(.startsAt(.init(9, 0))) == "starts at 09:00")
    }

    @Test func queueMenus() {
        let night = DownloadQueue(name: "Night queue", schedule: .init(startsAt: .init(1, 0)))
        #expect(MainText.startDetail(.main, files: 3) == "Running")
        #expect(MainText.startDetail(night, files: 1) == "Starts 01:00")
        #expect(MainText.startDetail(DownloadQueue(name: "Later"), files: 1) == "1 file")
        #expect(MainText.stopDetail(.main, files: 3) == "3 files")
        #expect(MainText.stopDetail(night, files: 1) == "Not running")
    }

    @Test func nextAndMissedRuns() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        calendar.locale = Locale(identifier: "en_US")
        // Tuesday 22 December 2026, 20:00
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 20)))
        func hours(_ count: Double) -> Date { now + count * 3600 }
        #expect(MainText.nextRun("Night queue", at: hours(5), now: now, calendar: calendar) == "Next: Night queue at 01:00")
        #expect(MainText.nextRun("Night queue", at: hours(53), now: now, calendar: calendar) == "Next: Night queue on Friday at 01:00")
        #expect(MainText.wait(until: hours(5), now: now, calendar: calendar) == "Wait until 01:00 tonight")
        #expect(MainText.wait(until: hours(14), now: now, calendar: calendar) == "Wait until 10:00 tomorrow")
        #expect(MainText.wait(until: hours(53), now: now, calendar: calendar) == "Wait until 01:00 on Friday")
        #expect(MainText.wait(until: nil, now: now, calendar: calendar) == "Skip this run")
    }

    @Test func finishActions() {
        #expect(FinishAction.allCases.map { MainText.finishAction($0).capitalizedFirst }
            == ["Leave the Mac on", "Quit this app", "Put the Mac to sleep", "Shut down the Mac"])
    }
}

@Suite struct FormatTests {
    @Test func sizesAndSpeeds() {
        #expect(Format.size(6_200_000_000) == "6.2 GB")
        #expect(Format.size(412_000_000) == "412 MB")
        #expect(Format.size(1_900_000_000, isEstimate: true) == "about 1.9 GB")
        #expect(Format.size(nil) == "Unknown")
        #expect(Format.speed(11_800_000) == "11.8 MB/s")
        #expect(Format.speed(0) == "0 MB/s")
        #expect(Format.speed(.infinity) == "0 MB/s")
    }

    @Test func times() {
        #expect(Format.time(44) == "44 s")
        #expect(Format.time(189) == "3 min 9 s")
        #expect(Format.time(7500) == "2 h 5 min")
        #expect(Format.time(90000) == "1 d 1 h")
        #expect(Format.time(nil) == "")
        #expect(Format.time(.infinity) == "")
    }

    @Test func dates() throws {
        #expect(Format.date(nil) == "")
        #expect(Format.date(Date()).hasPrefix("Today "))
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: Date()))
        #expect(Format.date(yesterday).hasPrefix("Yesterday "))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        #expect(Format.clock(Date(timeIntervalSince1970: 18 * 3600 + 120), calendar) == "18:02", "like the times of the queues")
    }

    @Test func everyFailureHasWords() {
        #expect(Format.failure(.loginRefused(realm: "Staff")) == "login refused")
        #expect(Format.failure(.diskFull(needed: 2, available: 1)) == "not enough disk space")
        #expect(Format.failure(.serverError(status: 503)) == "server error 503")
    }
}

@Suite struct LinkListTests {
    private let page = URL(string: "https://files.example.org/list")!

    private func source(_ links: [String], page: URL?, selected: Bool = false) -> LinkListSource {
        .browser(LinkList(page: page, links: links.map { .init(url: URL(string: $0)!) }, selected: selected, cookies: "session=1"))
    }

    @Test func onlyTickedLinksOfAPageAreAskedForTheirSize() {
        let entries = ["a.zip", "logout"].map { BatchEntry(url: page.appendingPathComponent($0), fileName: $0) }
        let fromPage = source(["https://files.example.org/a.zip"], page: page)
        #expect(fromPage.entriesToCheck(entries, ticked: [entries[0].id]) == [entries[0]])
        #expect(LinkListSource.clipboard.entriesToCheck(entries, ticked: []) == entries, "the user copied these")
    }

    @Test func cookiesStayOnTheSiteOfThePage() {
        let same = URL(string: "https://files.example.org:443/a.zip")!, plain = URL(string: "http://files.example.org/b.zip")!
        let otherPort = URL(string: "https://files.example.org:8443/a.zip")!
        let list = source([same.absoluteString, plain.absoluteString], page: page)
        #expect(list.context(for: same).cookies == "session=1")
        #expect(list.context(for: plain).cookies == nil)
        #expect(list.context(for: otherPort).cookies == nil)
        // The cookies were read for the https link, so they must not go to an http one.
        let mixed = source([same.absoluteString, plain.absoluteString], page: URL(string: "http://files.example.org/list"))
        #expect(mixed.context(for: plain).cookies == nil)
    }

    @Test func saysWhereTheLinksCameFrom() {
        #expect(source([], page: page).foundText(1) == "1 link found on the page.")
        #expect(source([], page: page, selected: true).foundText(3) == "3 links in your selection.")
        #expect(source([], page: nil, selected: true).foundText(3) == "3 links found.", "pasted or dropped")
    }
}
