import Foundation

/// The small file that tells a browser where the helper is and which extension may use it.
public struct HostManifest: Codable, Hashable, Sendable {
    public enum Family: Hashable, Sendable { case chromium, firefox }

    /// The id Chrome, Edge and Brave give the unpacked extension. It follows from "key" in the extension's manifest.json,
    /// so it is the same on every Mac and in every folder.
    public static let chromiumExtensionID = "pnkdgnhdoelbgedijakkehkakgphljff"
    public static let fileName = AppIdentity.nativeHostName + ".json"

    public var name = AppIdentity.nativeHostName
    public var description = AppIdentity.displayName
    /// Always absolute: browsers accept nothing else on macOS.
    public var path: String
    public var type = "stdio"
    public var allowedOrigins: [String]?
    public var allowedExtensions: [String]?

    enum CodingKeys: String, CodingKey {
        case name, description, path, type
        case allowedOrigins = "allowed_origins"
        case allowedExtensions = "allowed_extensions"
    }

    public init(helper: URL, family: Family) {
        path = helper.standardizedFileURL.path
        switch family {
        case .chromium: allowedOrigins = ["chrome-extension://\(Self.chromiumExtensionID)/"]
        case .firefox: allowedExtensions = [AppIdentity.firefoxExtensionID]
        }
    }

    /// Nil when `folder` has no readable helper file of this app.
    public init?(in folder: URL) {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(Self.fileName)),
              let manifest = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = manifest
    }

    /// Creates `folder` when needed and replaces an older file in one step.
    public func write(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: folder.appendingPathComponent(Self.fileName), options: .atomic)
    }
}
