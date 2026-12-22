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
}
