import Foundation
import os

public struct FrecencyRecord: Codable, Sendable, Equatable {
    public var openCount: Int
    public var lastOpenedAt: TimeInterval

    public init(openCount: Int, lastOpenedAt: TimeInterval) {
        self.openCount = openCount
        self.lastOpenedAt = lastOpenedAt
    }
}

public protocol FrecencyStoring: Sendable {
    func recordOpen(path: String, at timestamp: TimeInterval)
    func bonusSnapshot(now: TimeInterval) -> [String: Double]
    func bonus(for path: String, now: TimeInterval) -> Double
    func clear()
}

public extension FrecencyStoring {
    func recordOpen(path: String) {
        recordOpen(path: path, at: Date().timeIntervalSinceReferenceDate)
    }

    func bonusSnapshot() -> [String: Double] {
        bonusSnapshot(now: Date().timeIntervalSinceReferenceDate)
    }

    func bonus(for path: String) -> Double {
        bonus(for: path, now: Date().timeIntervalSinceReferenceDate)
    }
}

public final class JSONFrecencyStore: FrecencyStoring, @unchecked Sendable {
    public static let environmentPathKey = "ANYTHING_FRECENCY_PATH"
    public static let maxRecordCount = 500
    public static let halfLifeSeconds: TimeInterval = 14.0 * 86_400.0
    public static let maxBonus: Double = 180.0

    private static let logger = Logger(subsystem: "com.shenxian.Anything", category: "FrecencyStore")

    public let fileURL: URL
    private let lock = NSLock()
    private var records: [String: FrecencyRecord]

    public init(fileURL: URL? = nil) {
        let resolvedURL = AppSupportPaths.resolveFileURL(
            explicitURL: fileURL,
            environmentKey: Self.environmentPathKey,
            defaultFilename: "frecency.json"
        )
        self.fileURL = resolvedURL

        var initialRecords = Self.loadFromDisk(at: resolvedURL)
        Self.pruneIfNeeded(&initialRecords)
        self.records = initialRecords
    }

    public func recordOpen(path: String, at timestamp: TimeInterval) {
        let normalizedPath = Self.normalizePath(path)
        guard !normalizedPath.isEmpty else { return }

        lock.withLock {
            if var existing = records[normalizedPath] {
                existing.openCount += 1
                existing.lastOpenedAt = timestamp
                records[normalizedPath] = existing
            } else {
                records[normalizedPath] = FrecencyRecord(openCount: 1, lastOpenedAt: timestamp)
            }
            Self.pruneIfNeeded(&records)
            persistLocked(records)
        }
    }

    public func bonusSnapshot(now: TimeInterval) -> [String: Double] {
        let snapshot = lock.withLock { records }
        guard !snapshot.isEmpty else { return [:] }

        var bonuses: [String: Double] = [:]
        bonuses.reserveCapacity(snapshot.count)
        for (path, record) in snapshot {
            let value = Self.computeBonus(record: record, now: now)
            if value > 0 {
                bonuses[path] = value
            }
        }
        return bonuses
    }

    public func bonus(for path: String, now: TimeInterval) -> Double {
        let normalizedPath = Self.normalizePath(path)
        guard !normalizedPath.isEmpty else { return 0.0 }

        let record = lock.withLock { records[normalizedPath] }
        guard let record else { return 0.0 }
        return Self.computeBonus(record: record, now: now)
    }

    public func clear() {
        lock.withLock {
            records.removeAll()
            persistLocked(records)
        }
    }

    public static func computeBonus(record: FrecencyRecord, now: TimeInterval) -> Double {
        guard record.openCount > 0 else { return 0.0 }
        let ageSeconds = max(0.0, now - record.lastOpenedAt)
        let decay = exp(-log(2.0) * ageSeconds / halfLifeSeconds)
        let freqFactor = log2(Double(record.openCount) + 1.0)
        return min(maxBonus, 45.0 * freqFactor * (0.25 + 0.75 * decay))
    }

    public static func normalizePath(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return URL(fileURLWithPath: trimmed).standardized.path
    }

    public static func defaultFileURL() -> URL {
        AppSupportPaths.defaultFileURL(filename: "frecency.json")
    }

    // MARK: - Private

    private static func loadFromDisk(at url: URL) -> [String: FrecencyRecord] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return [:]
        }
        do {
            let data = try Data(contentsOf: url)
            let decoded = try JSONDecoder().decode([String: FrecencyRecord].self, from: data)
            return decoded.filter { !$0.key.isEmpty && $0.value.openCount > 0 }
        } catch {
            logger.warning(
                "Failed to load frecency store at \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            return [:]
        }
    }

    private static func pruneIfNeeded(_ records: inout [String: FrecencyRecord]) {
        guard records.count > maxRecordCount else { return }
        let overflow = records.count - maxRecordCount
        let oldestKeys = records
            .sorted { lhs, rhs in
                if lhs.value.lastOpenedAt != rhs.value.lastOpenedAt {
                    return lhs.value.lastOpenedAt < rhs.value.lastOpenedAt
                }
                return lhs.key < rhs.key
            }
            .prefix(overflow)
            .map(\.key)
        for key in oldestKeys {
            records.removeValue(forKey: key)
        }
    }

    private func persistLocked(_ records: [String: FrecencyRecord]) {
        let directory = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(records)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            Self.logger.error(
                "Failed to persist frecency store at \(self.fileURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
        }
    }
}
