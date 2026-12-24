import DownloadCore
import Foundation
import Testing
@testable import MacDownloadManager

@Suite struct DialogTextTests {
    private let downloads = URL(fileURLWithPath: "/Users/reader/Downloads", isDirectory: true)

    private func item(_ name: String, _ state: DownloadState, total: Int64? = 3_200_000_000, received: Int64 = 1_504_000_000) -> DownloadItem {
        DownloadItem(url: URL(string: "https://data.example.org/get/\(name)")!, fileName: name, folder: downloads,
                     state: state, totalBytes: total, receivedBytes: received)
    }

    @Test(arguments: ["https://files.example.org/a.zip", " http://files.example.org/a.zip\n"])
    func webURLsAreAccepted(_ text: String) {
        #expect(DialogText.webURL(text, addsScheme: false)?.lastPathComponent == "a.zip")
    }

    @Test(arguments: ["", "hello", "two words", "ftp://example.org/a", "file:///etc/hosts", "https://", "see https://example.org"])
    func otherTextIsNotAURL(_ text: String) {
        #expect(DialogText.webURL(text) == nil)
    }

    @Test func schemeIsAddedOnlyToTypedText() {
        #expect(DialogText.webURL("example.org/a.zip")?.absoluteString == "https://example.org/a.zip")
        #expect(DialogText.webURL("example.org/a.zip", addsScheme: false) == nil)
    }

    @Test func saveAsIsSplitIntoFolderAndName() throws {
        let absolute = try #require(DialogText.destination("/tmp/files/notes.zip", in: downloads))
        #expect(absolute.folder.path == "/tmp/files")
        #expect(absolute.name == "notes.zip")
        let home = try #require(DialogText.destination("~/notes.zip", in: downloads))
        #expect(home.folder.path == FileManager.default.homeDirectoryForCurrentUser.path)
        let nameOnly = try #require(DialogText.destination("notes.zip", in: downloads))
        #expect(nameOnly.folder == downloads)
    }

    @Test(arguments: ["", "  ", "~", "~/Downloads/", "/", "..", "/tmp/..", "files/notes.zip"])
    func saveAsWithoutAUsableNameIsRefused(_ text: String) {
        #expect(DialogText.destination(text, in: downloads) == nil)
    }

    @Test func keepBothFindsTheNextFreeName() {
        let taken: Set = ["report.pdf", "report (2).pdf", "README", "data.tar.gz"]
        #expect(DialogText.freeName("report.pdf") { taken.contains($0) } == "report (3).pdf")
        #expect(DialogText.freeName("README") { taken.contains($0) } == "README (2)")
        #expect(DialogText.freeName("data.tar.gz") { taken.contains($0) } == "data (2).tar.gz")
        #expect(DialogText.freeName("new.pdf") { taken.contains($0) } == "new.pdf")
    }

    @Test func fileInfoFollowsTheCheck() {
        var pending = PendingDownload(url: URL(string: "https://files.example.org/a.zip")!, fileName: "a.zip", folder: downloads)
        #expect(DialogText.summary(pending).title == "Checking…")
        #expect(DialogText.summary(pending).detail.contains("files.example.org"))

        pending.isChecking = false
        pending.totalBytes = 1_120_000_000
        pending.canResume = true
        pending.fetchedBytes = 86_000_000
        #expect(DialogText.summary(pending).title == Format.size(1_120_000_000))
        #expect(DialogText.summary(pending).detail
            == "Can be paused and resumed. Already fetched \(Format.size(86_000_000)) while you decide.")

        // The amber box below it says why, so this line names the file and its server.
        pending.canResume = false
        #expect(DialogText.summary(pending).title == "a.zip, \(Format.size(1_120_000_000))")
        #expect(DialogText.summary(pending).detail.hasPrefix("files.example.org. Already fetched "))
        pending.fetchedBytes = 0
        #expect(DialogText.summary(pending).detail == "files.example.org")
        pending.totalBytes = nil
        #expect(DialogText.summary(pending).title == "a.zip, size unknown")

        pending.problem = .notFound
        #expect(DialogText.summary(pending).detail == "File not found on the server.")
    }

    @Test func queueChoiceNamesTheStartTime() {
        var queue = DownloadQueue(name: "Night queue")
        #expect(DialogText.queueChoice(queue) == "Night queue")
        queue.schedule.startsAt = ClockTime(1, 0)
        #expect(DialogText.queueChoice(queue) == "Night queue, starts 01:00")
        queue.isRunning = true
        #expect(DialogText.queueChoice(queue) == "Night queue, running now", "a file added here starts at once")
    }

    @Test func folderIsRememberedOnlyWhenItIsTheOneOfTheCategory() {
        let category = DownloadCategory.defaults(downloads: downloads)[0]
        var pending = PendingDownload(url: URL(string: "https://files.example.org/a.zip")!, fileName: "a.zip",
                                      categoryID: category.id, folder: category.folder)
        #expect(DialogText.remembersFolder(pending, of: category))
        pending.folder = downloads.appendingPathComponent("Old", isDirectory: true)
        #expect(!DialogText.remembersFolder(pending, of: category), "the folder of the file that is replaced")
    }

    @Test func duplicateSaysWhenItWasDownloaded() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 15)))
        var earlier = item("report.pdf", .finished)
        earlier.dateFinished = now.addingTimeInterval(-3600)
        #expect(DialogText.duplicate(earlier, now: now, calendar: calendar).hasPrefix("report.pdf was downloaded today at "))
        earlier.dateFinished = now.addingTimeInterval(-86400)
        #expect(DialogText.duplicate(earlier, now: now, calendar: calendar).contains("downloaded yesterday at "))
        earlier.dateFinished = now.addingTimeInterval(-86400 * 9)
        #expect(DialogText.duplicate(earlier, now: now, calendar: calendar).contains("downloaded on "))
        #expect(DialogText.duplicate(item("report.pdf", .paused), now: now, calendar: calendar).contains("isn’t finished"))
    }

    @Test func streamTimeIsRounded() {
        #expect(DialogText.roughTime(nil) == "")
        #expect(DialogText.roughTime(20) == "about 1 min")
        #expect(DialogText.roughTime(290) == "about 5 min")
        #expect(DialogText.roughTime(7500) == "about 2 h 5 min")
    }

    @Test func statusNoteAppearsOnlyWhenThereIsSomethingToSay() {
        var file = item("a.zip", .downloading)
        #expect(DialogText.note(file) == nil)
        file.canResume = false
        #expect(DialogText.note(file) == "1 connection, because the server allows no more.")
        file.state = .retrying(attempt: 2, of: 10, next: Date(), reason: .noConnection)
        #expect(DialogText.note(file) == "No connection to the server. Trying again, attempt 2 of 10.")
    }

    @Test func connectionWithoutAKnownLength() {
        #expect(DialogText.connection(.init(id: 1, received: 5_000_000, length: nil, phase: .receiving)).downloaded == Format.size(5_000_000))
        let known = DialogText.connection(.init(id: 1, received: 5_000_000, length: 9_000_000, phase: .done))
        #expect(known.downloaded == "\(Format.size(5_000_000)) of \(Format.size(9_000_000))")
        let counting = DialogText.connection(.init(id: 1, received: 399_400_000, length: 775_000_000, phase: .receiving))
        #expect(counting.downloaded == "\(Format.size(399_000_000)) of \(Format.size(775_000_000))", "decimals would make it jump")
        #expect(known.info == "Finished")
    }

    @Test func failureReasonsEndWithOneFullStop() {
        #expect(DialogText.failure(.other("The request failed."), fileName: "a.zip") == "a.zip can’t be downloaded: The request failed.")
        #expect(DialogText.failure(.diskFull(needed: 780_000_000, available: 310_000_000), fileName: "a.zip")
            == "a.zip needs \(Format.size(780_000_000)), but the disk has only \(Format.size(310_000_000)) free.")
    }

    @Test func differentFileDoesNotInventSizes() {
        #expect(DialogText.differentFile(newSize: 3_400_000_000, oldSize: 3_200_000_000).contains(Format.size(3_400_000_000)))
        #expect(DialogText.differentFile(newSize: nil, oldSize: 3_200_000_000).hasPrefix("The new file is not the one you started"))
    }

    @Test func removingSaysWhatIsLost() {
        let finished = item("report.pdf", .finished), half = item("dataset.tar.gz", .urlExpired)
        #expect(DialogText.remove([finished]).title == "Remove report.pdf from the list?")
        #expect(DialogText.remove([half]).text
            == "This download isn’t finished. Removing it deletes the \(Format.size(1_504_000_000)) you have.")
        #expect(!DialogText.remove([item("new.zip", .notStarted, received: 0)]).text.contains("deletes"))
        #expect(DialogText.remove([finished, half]).text == "1 of them isn’t finished. "
            + "Removing them deletes the \(Format.size(1_504_000_000)) you have. Finished files stay on this Mac.")
        #expect(!DialogText.remove([half, half]).text.contains("Finished files"))
    }

    @Test func pausingAndQuittingUseTheirOwnWords() {
        let file = item("scans.tif", .downloading)
        #expect(DialogText.losing([file], quits: false)
            == "This server can’t resume scans.tif. If you pause, the download starts again from zero.")
        #expect(DialogText.losing([file, file], quits: true).contains("If you quit, they start again"))
    }

    @Test func getInfoFacts() {
        let expired = item("dataset.tar.gz", .urlExpired)
        #expect(DialogText.status(expired) == "URL expired at 47%")
        #expect(DialogText.stopped(expired) == "dataset.tar.gz stopped at 47%. You have \(Format.size(1_504_000_000)) of it.")
        #expect(DialogText.foundOn(.init(sourcePage: URL(string: "https://data.example.org/releases/"))) == "data.example.org/releases")
        #expect(DialogText.foundOn(.init(referrer: "https://data.example.org/list?page=2")) == "data.example.org/list")
        #expect(DialogText.foundOn(.init()) == nil)
    }
}
