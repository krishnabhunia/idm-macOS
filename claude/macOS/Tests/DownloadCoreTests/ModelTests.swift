import Foundation
import Testing
@testable import DownloadCore

@Suite struct ModelTests {
    @Test func cookiesAreNotEncoded() throws {
        let context = RequestContext(referrer: "https://example.org", cookies: "session=secret")
        let data = try JSONEncoder().encode(context)
        #expect(!String(decoding: data, as: UTF8.self).contains("secret"))
        #expect(try JSONDecoder().decode(RequestContext.self, from: data).cookies == nil)
    }

    @Test func settingsFromAnOlderVersionKeepTheirDefaults() throws {
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"connections": 4}"#.utf8))
        #expect(settings.connections == 4)
        #expect(settings.showsFileInfo)
    }

    @Test func whatHappensAtTheEndFollowsSettingsUntilChosen() throws {
        let new = CompletionOptions()
        #expect(new.showWindow == nil && new.notify == nil && new.playSound == nil && !new.openFile)
        let old = try JSONDecoder().decode(CompletionOptions.self, from: Data(#"{"showWindow":true,"notify":false,"playSound":false,"openFile":true}"#.utf8))
        #expect(old == CompletionOptions(showWindow: true, notify: false, playSound: false, openFile: true))
        #expect(try JSONDecoder().decode(CompletionOptions.self, from: JSONEncoder().encode(new)) == new)
    }

    @Test func downloadLaterHasNoQueueAtFirst() throws {
        #expect(AppSettings().queueForLater == nil)
        #expect(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).queueForLater == nil)
    }
}
