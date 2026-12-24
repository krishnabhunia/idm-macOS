import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public final class HTTPTransfer: Transferring {
    /// Fixed in the app. Tests use smaller numbers.
    struct Tuning: Sendable {
        /// A connection is not worth opening for less than this.
        var smallestSegment: Int64 = 1_000_000
        var tries = 5
        /// Doubles after every try.
        var firstWait = Duration.milliseconds(500)
        var freeSpace: @Sendable (URL) -> Int64? = PartFile.freeSpace
        var sync: @Sendable (PartFile) throws -> Void = { try $0.sync() }
    }

    private let limiter: any SpeedLimiting
    private let tuning: Tuning

    public init(limiter: any SpeedLimiting) {
        self.limiter = limiter
        tuning = Tuning()
    }

    init(limiter: any SpeedLimiting, tuning: Tuning) {
        self.limiter = limiter
        self.tuning = tuning
    }

    public func probe(_ request: TransferRequest) async throws -> ProbeResult {
        let connection = HTTPConnection(request)
        defer { connection.invalidate() }
        do {
            // Not HEAD: some servers refuse it, and only a real answer shows whether ranges work.
            var reply = try await connection.open(request.url, request, headers: ["Range": "bytes=0-0"])
            if !reply.isEmptyFile, reply.mayDislikeRanges || (reply.status == 206 && !reply.isPart(from: 0)) {
                reply = try await connection.open(request.url, request)
            }
            try reply.check()
            return reply.probe
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw HTTPSupport.failure(error)
        }
    }

    public func run(_ request: TransferRequest, onEvent: @escaping @Sendable (TransferEvent) -> Void) async throws -> TransferCheckpoint {
        try await TransferRun(request, limiter: limiter, tuning: tuning, onEvent: onEvent).run()
    }
}

extension HTTPConnection {
    /// Asks `url` on behalf of `request`. Cookies only go along to the server they belong to.
    func open(_ url: URL, _ request: TransferRequest, headers: [String: String] = [:]) async throws -> HTTPReply {
        let message = HTTPSupport.redirect(HTTPSupport.request(url, context: request.context, headers: headers), from: request.url)
        return HTTPReply(try await open(message), asked: url)
    }
}
