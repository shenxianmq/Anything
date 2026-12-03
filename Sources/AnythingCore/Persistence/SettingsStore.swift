import Foundation

public protocol SettingsStoring: Sendable {
    func load() throws -> SearchConfig
    func save(_ config: SearchConfig) throws
}

public final class JSONSettingsStore: SettingsStoring, Sendable {
    public static let environmentPathKey = "ANYTHING_SETTINGS_PATH"

    public let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL? = nil) {
        self.fileURL = AppSupportPaths.resolveFileURL(
            explicitURL: fileURL,
            environmentKey: Self.environmentPathKey,
            defaultFilename: "settings.json"
        )
    }

    public func load() throws -> SearchConfig {
        try lock.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                return SearchConfig.default
            }
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            return try decoder.decode(SearchConfig.self, from: data)
        }
    }

    public func save(_ config: SearchConfig) throws {
        try lock.withLock {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .deferredToDate
            let data = try encoder.encode(config)
            try data.write(to: fileURL, options: [.atomic])
        }
    }

    public static func defaultFileURL() -> URL {
        AppSupportPaths.defaultFileURL(filename: "settings.json")
    }
}
