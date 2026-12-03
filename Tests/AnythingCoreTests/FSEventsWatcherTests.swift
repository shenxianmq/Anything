import Foundation
import os
import XCTest
@testable import AnythingCore

final class FSEventsWatcherTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AnythingFSEventsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory, FileManager.default.fileExists(atPath: tempDirectory.path) {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        try super.tearDownWithError()
    }

    func testDetectsCreateModifyDeleteWithConfiguredVarPathMapping() async throws {
        let configuredRoot = IndexedFolder.normalizePath(tempDirectory.path)
        let eventsLock = OSAllocatedUnfairLock(initialState: [Set<String>]())

        let watcher = FSEventsWatcher(debounceInterval: 0.05) { affected in
            eventsLock.withLock { $0.append(affected) }
        }
        defer { watcher.stop() }

        watcher.updateWatchedPaths([configuredRoot])

        let testFile = tempDirectory.appendingPathComponent("live_test.txt")
        try Data("v1".utf8).write(to: testFile)

        try await waitUntil(timeout: 4.0) {
            eventsLock.withLock { batches in
                batches.contains(where: { $0.contains(configuredRoot) })
            }
        }

        eventsLock.withLock { $0.removeAll() }
        try FileManager.default.removeItem(at: testFile)

        try await waitUntil(timeout: 4.0) {
            eventsLock.withLock { batches in
                batches.contains(where: { $0.contains(configuredRoot) })
            }
        }
    }

    func testCoalescesBurstAndStopsCleanly() async throws {
        let configuredRoot = IndexedFolder.normalizePath(tempDirectory.path)
        let countLock = OSAllocatedUnfairLock(initialState: 0)

        let watcher = FSEventsWatcher(debounceInterval: 0.12) { _ in
            countLock.withLock { $0 += 1 }
        }
        watcher.updateWatchedPaths([configuredRoot])

        for i in 0..<50 {
            let file = tempDirectory.appendingPathComponent("burst_\(i).txt")
            try Data("item-\(i)".utf8).write(to: file)
        }

        try await waitUntil(timeout: 4.0) {
            countLock.withLock { $0 >= 1 }
        }
        // Allow trailing debounce window to settle
        try await Task.sleep(for: .milliseconds(250))

        let callbackCount = countLock.withLock { $0 }
        XCTAssertGreaterThanOrEqual(callbackCount, 1)
        XCTAssertLessThan(callbackCount, 15)

        watcher.stop()
        let countAtStop = countLock.withLock { $0 }
        try Data("after_stop".utf8).write(to: tempDirectory.appendingPathComponent("after_stop.txt"))
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(countLock.withLock { $0 }, countAtStop)
    }

    func testExcludedFoldersAndIgnoredPathsProduceZeroCallbacks() async throws {
        let configuredRoot = IndexedFolder.normalizePath(tempDirectory.path)
        let gitDir = tempDirectory.appendingPathComponent(".git", isDirectory: true)
        let nodeModulesDir = tempDirectory.appendingPathComponent("node_modules/pkg", isDirectory: true)
        let ignoredDir = tempDirectory.appendingPathComponent("app-support", isDirectory: true)
        let ignoredDirSnapshot = ignoredDir.appendingPathComponent("index-snapshot.json")
        let ignoredDirectFile = tempDirectory.appendingPathComponent("ignored-state.json")

        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nodeModulesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: ignoredDir, withIntermediateDirectories: true)

        let batchesLock = OSAllocatedUnfairLock(initialState: [FSEventsWatcher.ChangeBatch]())
        let watcher = FSEventsWatcher(batchDebounceInterval: 0.08) { batch in
            batchesLock.withLock { $0.append(batch) }
        }
        defer { watcher.stop() }

        watcher.updateConfiguration(
            watchedPaths: [configuredRoot],
            exclusions: ExclusionRules(
                excludedFolders: [".git", "node_modules"],
                excludedFilenames: ["*.tmp"]
            ),
            ignoredPaths: [ignoredDir.path, ignoredDirectFile.path]
        )

        // Allow FSEvents stream startup to settle
        try await Task.sleep(for: .milliseconds(150))

        // Write exclusively to excluded folders, excluded filename glob, ignored directory, and ignored file
        for i in 0..<10 {
            try Data("git-\(i)".utf8).write(to: gitDir.appendingPathComponent("index_\(i)"))
            try Data("mod-\(i)".utf8).write(to: nodeModulesDir.appendingPathComponent("file_\(i).js"))
        }
        try Data("tmp".utf8).write(to: tempDirectory.appendingPathComponent("scratch.tmp"))
        try Data(#"{"schemaVersion":2}"#.utf8).write(to: ignoredDirSnapshot, options: [.atomic])
        try Data(#"{"state":1}"#.utf8).write(to: ignoredDirectFile, options: [.atomic])

        try await Task.sleep(for: .milliseconds(450))
        let suppressedBatches = batchesLock.withLock { $0 }
        XCTAssertTrue(
            suppressedBatches.isEmpty,
            "Expected zero callbacks for excluded/ignored paths, got: \(suppressedBatches)"
        )

        // A normal file change MUST still trigger an incremental batch callback
        let normalFile = tempDirectory.appendingPathComponent("visible_ok.swift")
        try Data("let ok = true".utf8).write(to: normalFile)

        let canonicalNormal = ExclusionMatcher.canonicalPath(normalFile.path)
        try await waitUntil(timeout: 4.0) {
            batchesLock.withLock { batches in
                batches.contains { batch in
                    batch.fullRescanRoots.isEmpty
                        && (batch.changedPathsByRoot[configuredRoot]?.contains(canonicalNormal) == true)
                }
            }
        }
    }

    func testTrailingDebounceCoalescesSustainedBurstIntoFewCallbacks() async throws {
        let configuredRoot = IndexedFolder.normalizePath(tempDirectory.path)
        let batchesLock = OSAllocatedUnfairLock(initialState: [FSEventsWatcher.ChangeBatch]())

        let watcher = FSEventsWatcher(batchDebounceInterval: 0.15) { batch in
            batchesLock.withLock { $0.append(batch) }
        }
        defer { watcher.stop() }

        watcher.updateConfiguration(
            watchedPaths: [configuredRoot],
            exclusions: ExclusionRules(),
            ignoredPaths: []
        )
        try await Task.sleep(for: .milliseconds(100))

        // Write 30 files staggered every 10ms (~300ms total); trailing debounce should coalesce into 1-2 callbacks
        for i in 0..<30 {
            let file = tempDirectory.appendingPathComponent("stagger_\(i).txt")
            try Data("v-\(i)".utf8).write(to: file)
            try await Task.sleep(for: .milliseconds(10))
        }

        try await waitUntil(timeout: 4.0) {
            batchesLock.withLock { !$0.isEmpty }
        }
        try await Task.sleep(for: .milliseconds(350))

        let batches = batchesLock.withLock { $0 }
        XCTAssertGreaterThanOrEqual(batches.count, 1)
        XCTAssertLessThanOrEqual(batches.count, 3, "Trailing debounce should coalesce sustained burst; got \(batches.count) batches")
    }

    private func waitUntil(timeout: TimeInterval, condition: @Sendable () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out waiting for FSEvents callback")
    }
}
