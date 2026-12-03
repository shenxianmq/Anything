import Foundation

public final class FixtureWorkspace: @unchecked Sendable {
    public let rootURL: URL
    private let lock = NSLock()
    private var chmodRestores: [URL] = []

    public init(name: String = "ws") throws {
        let baseTmp = Self.e2eTempBaseURL()
        try FileManager.default.createDirectory(at: baseTmp, withIntermediateDirectories: true)
        let dir = baseTmp.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.rootURL = dir.standardizedFileURL
    }

    deinit {
        cleanup()
    }

    public static func repoRootURL(filePath: StaticString = #filePath) -> URL {
        if let envRoot = ProcessInfo.processInfo.environment["ANYTHING_E2E_REPO_ROOT"],
           !envRoot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: envRoot, isDirectory: true).standardizedFileURL
        }
        // .../E2E/Sources/E2ETestSupport/FixtureWorkspace.swift -> up 4 levels to repo root
        var url = URL(fileURLWithPath: "\(filePath)", isDirectory: false)
        for _ in 0..<4 {
            url.deleteLastPathComponent()
        }
        return url.standardizedFileURL
    }

    public static func e2eTempBaseURL() -> URL {
        let e2eDir = repoRootURL().appendingPathComponent("E2E", isDirectory: true)
        if FileManager.default.fileExists(atPath: e2eDir.path) {
            return e2eDir.appendingPathComponent(".e2e-tmp", isDirectory: true)
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("anything-e2e-tmp", isDirectory: true)
    }

    @discardableResult
    public func makeDirectory(_ relativePath: String) throws -> URL {
        let url = rootURL.appendingPathComponent(relativePath, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.standardizedFileURL
    }

    @discardableResult
    public func writeText(_ relativePath: String, content: String) throws -> URL {
        let data = Data(content.utf8)
        return try writeData(relativePath, data: data)
    }

    @discardableResult
    public func writeData(_ relativePath: String, data: Data) throws -> URL {
        let url = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic])
        return url.standardizedFileURL
    }

    public func fileURL(_ relativePath: String) -> URL {
        rootURL.appendingPathComponent(relativePath, isDirectory: false).standardizedFileURL
    }

    public func setHiddenFlag(_ relativePath: String, hidden: Bool = true) throws {
        let target = fileURL(relativePath)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/chflags")
        process.arguments = [hidden ? "hidden" : "nohidden", target.path]
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            throw NSError(
                domain: "FixtureWorkspace",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "chflags failed for \(target.path)"]
            )
        }
    }

    public func setPOSIXPermissions(_ relativePath: String, mode: Int) throws {
        let target = fileURL(relativePath)
        lock.withLock {
            chmodRestores.append(target)
        }
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: target.path)
    }

    @discardableResult
    public func createIcloudPlaceholder(
        directory: String = "",
        originalName: String
    ) throws -> URL {
        let placeholderName = ".\(originalName).icloud"
        let rel = directory.isEmpty ? placeholderName : "\(directory)/\(placeholderName)"
        let plist: [String: Any] = [
            "NSURLFileResourceTypeKey": "NSURLFileResourceTypeRegular",
            "NSURLNameKey": originalName
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        return try writeData(rel, data: data)
    }

    @discardableResult
    public func createSymlink(at relativePath: String, destinationPath: String) throws -> URL {
        let linkURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        try FileManager.default.createDirectory(at: linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: linkURL.path, withDestinationPath: destinationPath)
        return linkURL.standardizedFileURL
    }

    public func cleanup() {
        let toRestore: [URL] = lock.withLock {
            let items = chmodRestores
            chmodRestores.removeAll()
            return items
        }
        for url in toRestore.reversed() {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        if FileManager.default.fileExists(atPath: rootURL.path) {
            try? FileManager.default.removeItem(at: rootURL)
        }
    }

    public static func waitUntil(
        timeout: TimeInterval = 4.0,
        pollInterval: TimeInterval = 0.05,
        _ condition: @Sendable () async -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() {
                return true
            }
            let nanos = UInt64(max(10_000_000, pollInterval * 1_000_000_000))
            try? await Task.sleep(nanoseconds: nanos)
        }
        return await condition()
    }

    public static func percentile(_ values: [Double], p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let clamped = min(max(p, 0.0), 1.0)
        let index = Int(ceil(clamped * Double(sorted.count))) - 1
        return sorted[max(0, min(sorted.count - 1, index))]
    }
}
