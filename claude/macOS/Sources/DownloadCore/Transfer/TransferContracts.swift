import Foundation

public struct TransferRequest: Sendable {
    public var id: UUID
    public var url: URL
    /// Where the bytes go while the download runs. Segments are written at their own offsets.
    public var partFile: URL
    public var context: RequestContext
    public var credential: Credential?
    public var connections: Int
    /// Non-nil to continue an earlier transfer. Nil starts from zero and replaces what `partFile` holds.
    public var checkpoint: TransferCheckpoint?
    public var proxy: ProxySettings
    public var proxyPassword: String?

    public init(id: UUID, url: URL, partFile: URL, context: RequestContext = .init(), credential: Credential? = nil,
                connections: Int = 8, checkpoint: TransferCheckpoint? = nil, proxy: ProxySettings = .init(), proxyPassword: String? = nil) {
        self.id = id; self.url = url; self.partFile = partFile; self.context = context; self.credential = credential
        self.connections = connections; self.checkpoint = checkpoint; self.proxy = proxy; self.proxyPassword = proxyPassword
    }
}

public struct ProbeResult: Hashable, Sendable {
    public var finalURL: URL
    /// From Content-Disposition, else the URL, else nil. Already safe to use as a file name.
    public var suggestedName: String?
    public var mimeType: String?
    public var totalBytes: Int64?
    /// True only when the server answered a range request with a correct 206.
    public var acceptsRanges: Bool
    public var validator: ResourceValidator
    public init(finalURL: URL, suggestedName: String? = nil, mimeType: String? = nil, totalBytes: Int64? = nil,
                acceptsRanges: Bool = false, validator: ResourceValidator = .init()) {
        self.finalURL = finalURL; self.suggestedName = suggestedName; self.mimeType = mimeType
        self.totalBytes = totalBytes; self.acceptsRanges = acceptsRanges; self.validator = validator
    }
}

public struct ConnectionProgress: Hashable, Sendable, Identifiable {
    public enum Phase: String, Hashable, Sendable { case connecting, receiving, waiting, done }
    public var id: Int
    public var received: Int64
    public var length: Int64?
    public var bytesPerSecond: Double
    public var phase: Phase
    public init(id: Int, received: Int64, length: Int64?, bytesPerSecond: Double = 0, phase: Phase = .connecting) {
        self.id = id; self.received = received; self.length = length; self.bytesPerSecond = bytesPerSecond; self.phase = phase
    }
}

public struct TransferProgress: Hashable, Sendable {
    public var received: Int64
    public var total: Int64?
    public var bytesPerSecond: Double
    /// Without connections the server refused: one entry can mean that it allows no more.
    public var connections: [ConnectionProgress]
    public init(received: Int64, total: Int64?, bytesPerSecond: Double = 0, connections: [ConnectionProgress] = []) {
        self.received = received; self.total = total; self.bytesPerSecond = bytesPerSecond; self.connections = connections
    }
}

public enum TransferEvent: Sendable {
    /// First answer from the server. Sent once per run.
    case connected(ProbeResult)
    /// At most about four times a second.
    case progress(TransferProgress)
    /// Safe to store: every byte it counts is in `partFile`, also after a power loss. Sent about every five seconds and before
    /// `run` returns or throws.
    /// Only a new transfer that fails before the server answers sends none.
    case checkpoint(TransferCheckpoint)
}

/// Fetches ordinary files over HTTP and HTTPS.
public protocol Transferring: Sendable {
    /// Asks the server about a file without fetching it all. Throws `DownloadFailure`.
    func probe(_ request: TransferRequest) async throws -> ProbeResult
    /// Fetches the whole file. Cancelling the task pauses it: a last `.checkpoint` is sent, then `CancellationError` is thrown.
    /// Other problems are thrown as `DownloadFailure`. An expired or refused URL on a resumed file is `.forbidden` or `.notFound`.
    func run(_ request: TransferRequest, onEvent: @escaping @Sendable (TransferEvent) -> Void) async throws -> TransferCheckpoint
}

/// Shares out bandwidth. One instance is used by every transfer.
public protocol SpeedLimiting: Sendable {
    /// Waits until `bytes` may be used by download `id`.
    func acquire(_ bytes: Int, for id: UUID) async throws
    /// Nil means no limit. The total always applies; `limit(for:)` applies as well.
    func setTotal(_ bytesPerSecond: Int64?) async
    func setLimit(_ bytesPerSecond: Int64?, for id: UUID) async
}
