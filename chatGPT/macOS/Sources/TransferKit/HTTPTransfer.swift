import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct TransferProgress: Codable, Equatable, Sendable {
    public let downloaded: Int64
    public let total: Int64?
    public let bytesPerSecond: Double
    public let resumable: Bool
    public let connections: [ConnectionProgress]
}

public struct ConnectionProgress: Codable, Equatable, Sendable, Identifiable {
    public let id: Int
    public let offset: Int64
    public let downloaded: Int64
    public let total: Int64?
    public let bytesPerSecond: Double
    public let state: String
}

public enum TransferError: LocalizedError, Equatable {
    case expired(Int)
    case httpStatus(Int)
    case invalidRequest
    case invalidResponse
    case sourceChanged
    case incomplete
    case destinationExists
    case invalidPartial
    case alreadyRunning

    public var errorDescription: String? {
        switch self {
        case .expired(let status):
            return "The link is unavailable (HTTP \(status)). Check site access or supply a fresh link."
        case .httpStatus(401): return "Check this site's login in Site logins."
        case .httpStatus(let status): return "The server returned HTTP \(status)."
        case .invalidRequest: return "Use an HTTP or HTTPS link without an embedded login."
        case .invalidResponse: return "The server returned unexpected file information."
        case .sourceChanged: return "The file or its range support changed during download. Retry the transfer."
        case .incomplete: return "The server did not deliver the expected number of bytes."
        case .destinationExists: return "A file already exists at this location. Choose another name or folder."
        case .invalidPartial: return "The partial download cannot be used safely."
        case .alreadyRunning: return "This transfer is already running."
        }
    }
}

/// One attempt for one download. To resume after cancellation or relaunch, create
/// another attempt with the same private per-download partial directory.
/// The owner may remove that directory after run returns to discard a download.
public final class HTTPTransfer: @unchecked Sendable {
    private let request: URLRequest
    private let destination: URL
    private let partialDirectory: URL
    private let maxConnections: Int
    private let credential: ChallengeCredential
    private let control: TransferControl

    public init(request: URLRequest, destination: URL, partialDirectory: URL,
                maxConnections: Int = 8, speedLimit: Int64? = nil,
                credential: @escaping @Sendable () -> URLCredential? = { nil }) {
        self.request = request
        self.destination = destination
        self.partialDirectory = partialDirectory
        self.maxConnections = min(8, max(1, maxConnections))
        self.credential = ChallengeCredential(credential)
        self.control = TransferControl()
        control.setLimit(speedLimit)
    }

    /// Applies to all connections of this transfer together. Nil removes the cap.
    public func setSpeedLimit(_ bytesPerSecond: Int64?) { control.setLimit(bytesPerSecond) }

    /// Interrupts network requests and rate-limit waits. Keeps verified partial files.
    public func cancel() { control.cancel() }

    /// Progress is serialized on background threads. Cancellation throws CancellationError.
    public func run(_ onProgress: @escaping @Sendable (TransferProgress) -> Void) async throws {
        try await withTaskCancellationHandler {
            try control.begin()
            guard let url = request.url, url.isDownloadURL, request.httpMethod == "GET",
                  request.httpBody == nil, request.httpBodyStream == nil,
                  destination.isFileURL, partialDirectory.isFileURL else { throw TransferError.invalidRequest }
            let store = try PartStore(directory: partialDirectory, destination: destination)
            defer { store.closeStore() }
            let meter = ProgressMeter(onProgress)
            var published = false
            defer { meter.stop(completed: published) }
            let client = HTTPClient(request: request, credential: credential, control: control)
            let attempt = Attempt(store: store, meter: meter, connections: maxConnections)
            try await client.fetch(.probe, attempt: attempt)
            try control.check()
            // Servers ignoring Range send a full 200, which the probe streams
            // directly. Servers rejecting the probe get one ordinary GET.
            if attempt.plan == nil {
                try await client.fetch(.whole, attempt: attempt)
            } else if let plan = attempt.plan, plan.validator != nil {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for part in attempt.parts where !part.isComplete {
                        group.addTask { try await client.fetch(.range(plan, part), attempt: attempt) }
                    }
                    while try await group.next() != nil {}
                }
            }
            try control.check()
            try store.publish(attempt.parts, control: control)
            published = true
        } onCancel: {
            self.cancel()
        }
    }
}

/// The probe prepares the plan and parts before any parallel requests start.
/// Thereafter each part has one writer. The meter serializes progress reports.
final class Attempt: @unchecked Sendable {
    private let store: PartStore
    private let connections: Int
    let meter: ProgressMeter
    private(set) var plan: Plan?
    private(set) var parts: [Part] = []

    init(store: PartStore, meter: ProgressMeter, connections: Int) {
        self.store = store
        self.meter = meter
        self.connections = connections
    }

    func prepare(url: URL, length: Int64?, validator: Validator?) throws {
        let plan = Plan(url: url, length: length, validator: validator, connections: connections)
        parts = try store.openParts(for: plan)
        self.plan = plan
        meter.start(plan, parts: parts)
    }
}

extension URL {
    var isDownloadURL: Bool {
        ["http", "https"].contains(scheme?.lowercased()) && host?.isEmpty == false &&
            user == nil && password == nil
    }

    func sameOrigin(as other: URL) -> Bool {
        let defaultPort = scheme?.lowercased() == "https" ? 443 : 80
        return scheme?.lowercased() == other.scheme?.lowercased() &&
            host?.lowercased() == other.host?.lowercased() &&
            (port ?? defaultPort) == (other.port ?? defaultPort)
    }
}
