import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Network)
import Network
#endif

/// Session settings and requests shared by file downloads and streams.
public enum HTTPSupport {
    /// Used when the browser did not say which one it has.
    public static let defaultUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0 Safari/605.1.15"

    /// No cache and no shared cookies: what a request sends is only what `RequestContext` holds.
    public static func configuration(proxy: ProxySettings, proxyPassword: String?) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.httpMaximumConnectionsPerHost = 64
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60 * 60 * 24 * 30
        apply(proxy, password: proxyPassword, to: configuration)
        return configuration
    }

    /// Whether both addresses belong to the same server: same scheme, host and port.
    public static func isSameSite(_ a: URL, _ b: URL) -> Bool {
        a.scheme?.lowercased() == b.scheme?.lowercased() && a.host?.lowercased() == b.host?.lowercased() && a.effectivePort == b.effectivePort
    }

    /// Whether the login for `url` may be given to this server. One that moves its own address from HTTP to HTTPS is still the same.
    static func isLoginServer(_ host: String, port: Int, for url: URL) -> Bool {
        guard host.lowercased() == url.host?.lowercased() else { return false }
        return port == url.effectivePort || (url.effectivePort == 80 && port == 443)
    }

    /// What browsers send as `Referer`: the whole address to the same site, only the site to others, nothing from HTTPS to HTTP.
    static func referrer(_ page: String, for url: URL) -> String? {
        guard let address = URL(string: page), address.isWeb, var parts = URLComponents(url: address, resolvingAgainstBaseURL: true) else { return nil }
        parts.fragment = nil
        parts.user = nil
        parts.password = nil
        if !isSameSite(address, url) {
            if address.scheme?.lowercased() == "https", url.scheme?.lowercased() == "http" { return nil }
            parts.path = "/"
            parts.query = nil
        }
        return parts.string
    }

    /// Asks for the bytes as stored: a compressed reply would not match the byte ranges.
    public static func request(_ url: URL, context: RequestContext, headers: [String: String] = [:]) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(context.userAgent ?? defaultUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let referrer = context.referrer.flatMap({ Self.referrer($0, for: url) }) { request.setValue(referrer, forHTTPHeaderField: "Referer") }
        if let cookies = context.cookies { request.setValue(cookies, forHTTPHeaderField: "Cookie") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    /// The request to follow after a redirect. Cookies and logins stay with the site they belong to.
    public static func redirect(_ next: URLRequest, from old: URL?) -> URLRequest {
        guard let old, let new = next.url, !isSameSite(old, new) else { return next }
        var request = next
        request.setValue(next.value(forHTTPHeaderField: "Referer").flatMap { referrer($0, for: new) }, forHTTPHeaderField: "Referer")
        request.setValue(nil, forHTTPHeaderField: "Cookie")
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        return request
    }

    public static func failure(status: Int, realm: String? = nil) -> DownloadFailure {
        switch status {
        case 401, 407: .loginRefused(realm: realm)
        case 403: .forbidden
        case 404, 410: .notFound
        default: .serverError(status: status)
        }
    }

    public static func failure(_ error: any Error) -> DownloadFailure {
        if let failure = error as? DownloadFailure { return failure }
        guard let error = error as? URLError else { return .other(error.localizedDescription) }
        switch error.code {
        // Foundation on Linux says `.unknown` when a connection breaks off.
        case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .dataNotAllowed, .unknown: return .noConnection
        case .timedOut: return .timedOut
        case .cannotFindHost, .dnsLookupFailed: return .hostNotFound
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot: return .insecureConnection(error.localizedDescription)
        case .userAuthenticationRequired: return .loginRefused(realm: nil)
        default: return .other(error.localizedDescription)
        }
    }

    private static func apply(_ proxy: ProxySettings, password: String?, to configuration: URLSessionConfiguration) {
        #if canImport(Network)
        switch proxy.mode {
        case .system: break
        case .none: configuration.connectionProxyDictionary = [:]
        case .custom:
            guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: proxy.port)), !proxy.server.isEmpty else { return }
            let endpoint = NWEndpoint.hostPort(host: .init(proxy.server), port: port)
            var settings = switch proxy.kind {
            case .http: ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: nil)
            case .https: ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: NWProtocolTLS.Options())
            case .socks5: ProxyConfiguration(socksv5Proxy: endpoint)
            }
            if !proxy.userName.isEmpty { settings.applyCredential(username: proxy.userName, password: password ?? "") }
            settings.excludedDomains = proxy.exceptions.map { $0.hasPrefix("*.") ? String($0.dropFirst(2)) : $0 }
            settings.allowFailover = false
            configuration.proxyConfigurations = [settings]
        }
        #endif
    }
}

extension URL {
    var effectivePort: Int { port ?? (scheme?.lowercased() == "https" ? 443 : 80) }
}
