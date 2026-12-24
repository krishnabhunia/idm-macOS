import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import DownloadCore

@Suite struct HTTPSupportTests {
    private func url(_ text: String) -> URL { URL(string: text)! }

    @Test(arguments: [
        ("https://a.example/x", "https://A.example:443/y?z", true), ("http://a.example", "http://a.example:80/", true),
        ("https://a.example/x", "http://a.example/x", false), ("https://a.example/x", "https://a.example:8443/x", false),
        ("https://a.example/x", "https://b.example/x", false),
    ])
    func sameSite(a: String, b: String, isSame: Bool) {
        #expect(HTTPSupport.isSameSite(url(a), url(b)) == isSame)
        #expect(HTTPSupport.isSameSite(url(b), url(a)) == isSame)
    }

    @Test(arguments: [
        ("https://a.example/f", "https://a.example/p?token=1"), ("https://cdn.example.net/f", "https://a.example/"),
        ("https://a.example:8443/f", "https://a.example/"), ("http://cdn.example.net/f", nil), ("http://a.example/f", nil),
    ])
    func otherSitesLearnOnlyTheSiteOfThePage(target: String, referrer: String?) {
        let context = RequestContext(referrer: "https://a.example/p?token=1#user=7")
        #expect(HTTPSupport.request(url(target), context: context).value(forHTTPHeaderField: "Referer") == referrer)
    }

    @Test func thePortBelongsToTheSiteOfThePage() {
        let context = RequestContext(referrer: "http://ann:secret@a.example:8080/p?token=1")
        let request = HTTPSupport.request(url("https://b.example/f"), context: context)
        #expect(request.value(forHTTPHeaderField: "Referer") == "http://a.example:8080/")
        #expect(HTTPSupport.request(url("https://b.example/f"), context: .init(referrer: "about:blank")).value(forHTTPHeaderField: "Referer") == nil)
    }

    @Test func aRedirectToAnotherSiteCutsWhatItSends() {
        let old = url("https://a.example/x")
        func follow(_ target: String) -> URLRequest {
            var next = URLRequest(url: url(target))
            next.setValue("https://a.example/p?token=1", forHTTPHeaderField: "Referer")
            next.setValue("session=1", forHTTPHeaderField: "Cookie")
            next.setValue("Basic x", forHTTPHeaderField: "Authorization")
            return HTTPSupport.redirect(next, from: old)
        }
        let other = follow("https://cdn.example.net/x")
        #expect(other.value(forHTTPHeaderField: "Referer") == "https://a.example/")
        #expect(other.value(forHTTPHeaderField: "Cookie") == nil && other.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(follow("http://cdn.example.net/x").value(forHTTPHeaderField: "Referer") == nil)
        let same = follow("https://a.example:443/y")
        #expect(same.value(forHTTPHeaderField: "Referer") == "https://a.example/p?token=1")
        #expect(same.value(forHTTPHeaderField: "Cookie") == "session=1")
    }

    @Test func theLoginStaysWithItsServer() {
        let https = url("https://a.example/list.m3u8"), http = url("http://a.example/list.m3u8")
        #expect(HTTPSupport.isLoginServer("A.example", port: 443, for: https))
        #expect(!HTTPSupport.isLoginServer("a.example", port: 80, for: https))
        #expect(!HTTPSupport.isLoginServer("a.example", port: 8443, for: https))
        #expect(!HTTPSupport.isLoginServer("b.example", port: 443, for: https))
        // The step from HTTP to HTTPS is allowed.
        #expect(HTTPSupport.isLoginServer("a.example", port: 443, for: http))
    }
}
