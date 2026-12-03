import AnythingCore
import E2ETestSupport
import Foundation
import XCTest

final class Tier2_F10_BenchmarkTests: XCTestCase {
    func testRapidKeystrokeSequenceStaysUnder50msP95() async throws {
        let ws = try FixtureWorkspace(name: "t2-f10-keystroke")
        defer { ws.cleanup() }

        let corpusDir = try ws.makeDirectory("Corpus")
        _ = try SyntheticCorpusGenerator.generate(in: corpusDir, totalFiles: 5_200, includeExcludedDirs: false)

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: corpusDir.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let sequence = ["a", "ad", "ada", "adap", "adapt", "adapte", "adapter"]
        _ = await engine.search(SearchQuery(rawText: "adapter"))

        let clock = ContinuousClock()
        var samplesMs: [Double] = []
        for _ in 0..<10 {
            for q in sequence {
                let elapsed = await clock.measure {
                    _ = await engine.search(SearchQuery(rawText: q, maxResults: 50))
                }
                let ms = Double(elapsed.components.seconds) * 1_000.0 + Double(elapsed.components.attoseconds) / 1e15
                samplesMs.append(ms)
            }
        }

        let p95 = FixtureWorkspace.percentile(samplesMs, p: 0.95)
        XCTAssertLessThan(p95, 50.0, "Rapid keystroke p95 \(p95) ms >= 50 ms")
    }

    func testSingleCharHighFanoutQueryCappedUnder50ms() async throws {
        let ws = try FixtureWorkspace(name: "t2-f10-fanout")
        defer { ws.cleanup() }

        let corpusDir = try ws.makeDirectory("Corpus")
        _ = try SyntheticCorpusGenerator.generate(in: corpusDir, totalFiles: 5_200, includeExcludedDirs: false)

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: corpusDir.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let clock = ContinuousClock()
        for q in ["e", "a"] {
            var count = 0
            let elapsed = await clock.measure {
                let results = await engine.search(SearchQuery(rawText: q, maxResults: 50))
                count = results.count
            }
            let ms = Double(elapsed.components.seconds) * 1_000.0 + Double(elapsed.components.attoseconds) / 1e15
            XCTAssertLessThanOrEqual(count, 50)
            XCTAssertLessThan(ms, 50.0, "Single-char query '\(q)' took \(ms) ms")
        }
    }

    func testHeavyCJKCorpus50PercentChineseStaysUnder50msP95() async throws {
        let ws = try FixtureWorkspace(name: "t2-f10-cjk50")
        defer { ws.cleanup() }

        let corpusDir = try ws.makeDirectory("CorpusCJK")
        let summary = try SyntheticCorpusGenerator.generate(
            in: corpusDir,
            totalFiles: 5_200,
            cjkRatio: 0.50,
            includeExcludedDirs: false
        )
        XCTAssertGreaterThanOrEqual(summary.cjkFileCount, 2_500)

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
        XCTAssertLessThan(p95, 50.0, "Heavy CJK corpus p95 \(p95) ms >= 50 ms")
    }

    func testContentScanCancellationLatencyUnder200ms() async throws {
        let ws = try FixtureWorkspace(name: "t2-f10-cancel")
        defer { ws.cleanup() }

        let body = String(repeating: "synthetic content search payload line\n", count: 1_500)
        var entries: [FileEntry] = []
        for i in 0..<1_000 {
            let url = try ws.writeText("doc_\(i).txt", content: body)
            entries.append(FileEntry(path: url.path, name: "doc_\(i).txt", size: UInt64(body.utf8.count), modifiedAt: 1))
        }

        let scanner = ContentScanner()
        let task = Task {
            await scanner.scan(entries: entries, query: "NO_SUCH_NEEDLE_IN_CORPUS", maxResults: 10)
        }
        try? await Task.sleep(nanoseconds: 10_000_000)

        let cancelStart = ContinuousClock.now
        task.cancel()
        _ = await task.value
        let cancelElapsed = ContinuousClock.now - cancelStart
        let cancelMs = Double(cancelElapsed.components.seconds) * 1_000.0 + Double(cancelElapsed.components.attoseconds) / 1e15
        XCTAssertLessThan(cancelMs, 200.0, "Cancellation drain took \(cancelMs) ms (> 200 ms)")
    }

    func testRepeated100QueryStressShowsNoDegradation() async throws {
        let ws = try FixtureWorkspace(name: "t2-f10-stress")
        defer { ws.cleanup() }

        let corpusDir = try ws.makeDirectory("CorpusStress")
        let summary = try SyntheticCorpusGenerator.generate(in: corpusDir, totalFiles: 5_200, includeExcludedDirs: false)

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: corpusDir.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let clock = ContinuousClock()
        var samplesMs: [Double] = []
        for i in 0..<100 {
            let q = summary.sampleQueries[i % summary.sampleQueries.count]
            let elapsed = await clock.measure {
                _ = await engine.search(SearchQuery(rawText: q, maxResults: 50))
            }
            let ms = Double(elapsed.components.seconds) * 1_000.0 + Double(elapsed.components.attoseconds) / 1e15
            samplesMs.append(ms)
        }

        let p95 = FixtureWorkspace.percentile(samplesMs, p: 0.95)
        let tailP95 = FixtureWorkspace.percentile(Array(samplesMs.suffix(20)), p: 0.95)
        XCTAssertLessThan(p95, 50.0)
        XCTAssertLessThan(tailP95, 50.0)
    }
}
