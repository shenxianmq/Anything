import AnythingCore
import E2ETestSupport
import Foundation
import XCTest

final class Tier1_F10_BenchmarkTests: XCTestCase {
    func testDeterministicCorpusGenerates5000PlusFiles() throws {
        let ws = try FixtureWorkspace(name: "f10-gen")
        defer { ws.cleanup() }

        let summary = try SyntheticCorpusGenerator.generate(in: ws.rootURL, totalFiles: 5_200, includeExcludedDirs: false)
        XCTAssertGreaterThanOrEqual(summary.fileCount, 5_000)
        XCTAssertGreaterThan(summary.cjkFileCount, 500)
        XCTAssertEqual(summary.sentinelContentPaths.count, 3)
    }

    func testFullIndexBuildCompletesAndCountsAllEntries() async throws {
        let ws = try FixtureWorkspace(name: "f10-index")
        defer { ws.cleanup() }

        let corpusDir = try ws.makeDirectory("Corpus")
        let summary = try SyntheticCorpusGenerator.generate(in: corpusDir, totalFiles: 5_100, includeExcludedDirs: false)

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: corpusDir.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let count = await engine.entryCount()
        XCTAssertGreaterThanOrEqual(count, summary.fileCount)
    }

    func testIncrementalFilenameSearchP95Under50ms() async throws {
        let ws = try FixtureWorkspace(name: "f10-p95")
        defer { ws.cleanup() }

        let corpusDir = try ws.makeDirectory("Corpus")
        let summary = try SyntheticCorpusGenerator.generate(in: corpusDir, totalFiles: 5_200, includeExcludedDirs: false)

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: corpusDir.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        // Warmup
        _ = await engine.search(SearchQuery(rawText: "engine"))

        let clock = ContinuousClock()
        var samplesMs: [Double] = []
        for i in 0..<50 {
            let q = summary.sampleQueries[i % summary.sampleQueries.count]
            let elapsed = await clock.measure {
                let results = await engine.search(SearchQuery(rawText: q, maxResults: 50))
                XCTAssertFalse(results.isEmpty)
            }
            let ms = Double(elapsed.components.seconds) * 1_000.0 + Double(elapsed.components.attoseconds) / 1e15
            samplesMs.append(ms)
        }

        let p95 = FixtureWorkspace.percentile(samplesMs, p: 0.95)
        XCTAssertLessThan(p95, 50.0, "Filename incremental search p95 \(p95) ms exceeded 50 ms")
    }

    func testPinyinInitialSearchP95Under50ms() async throws {
        let ws = try FixtureWorkspace(name: "f10-pinyin-p95")
        defer { ws.cleanup() }

        let corpusDir = try ws.makeDirectory("Corpus")
        let summary = try SyntheticCorpusGenerator.generate(in: corpusDir, totalFiles: 5_200, includeExcludedDirs: false)

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: corpusDir.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        _ = await engine.search(SearchQuery(rawText: "xmxqwd"))

        let clock = ContinuousClock()
        var samplesMs: [Double] = []
        for i in 0..<30 {
            let q = summary.sampleCJKQueries[i % summary.sampleCJKQueries.count]
            let elapsed = await clock.measure {
                let results = await engine.search(SearchQuery(rawText: q, maxResults: 50))
                XCTAssertFalse(results.isEmpty)
            }
            let ms = Double(elapsed.components.seconds) * 1_000.0 + Double(elapsed.components.attoseconds) / 1e15
            samplesMs.append(ms)
        }

        let p95 = FixtureWorkspace.percentile(samplesMs, p: 0.95)
        XCTAssertLessThan(p95, 50.0, "Pinyin search p95 \(p95) ms exceeded 50 ms")
    }

    func testScopedContentSearchFindsTargetInCorpus() async throws {
        let ws = try FixtureWorkspace(name: "f10-content")
        defer { ws.cleanup() }

        let corpusDir = try ws.makeDirectory("Corpus")
        let summary = try SyntheticCorpusGenerator.generate(in: corpusDir, totalFiles: 5_000, includeExcludedDirs: false)

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: corpusDir.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let results = await engine.searchContent(SearchQuery(rawText: "BENCH_NEEDLE_9941", searchContent: true, maxResults: 20))
        XCTAssertEqual(Set(results.map(\.entry.path)), Set(summary.sentinelContentPaths.map(\.path)))
    }
}
