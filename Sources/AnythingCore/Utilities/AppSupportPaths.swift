import Foundation

enum AppSupportPaths {
    static func environmentOverrideURL(forKey key: String) -> URL? {
        guard let rawValue = ProcessInfo.processInfo.environment[key] else {
            return nil
        }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: false).standardizedFileURL
    }

    static func defaultFileURL(filename: String) -> URL {
        let baseDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return baseDir
            .appendingPathComponent("Anything", isDirectory: true)
            .appendingPathComponent(filename, isDirectory: false)
    }

    static func resolveFileURL(
        explicitURL: URL?,
        environmentKey: String,
        defaultFilename: String
    ) -> URL {
        if let explicitURL {
            return explicitURL
        }
        if let envURL = environmentOverrideURL(forKey: environmentKey) {
            return envURL
        }
        return defaultFileURL(filename: defaultFilename)
    }
}
