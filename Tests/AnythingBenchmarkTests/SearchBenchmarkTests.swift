@testable import AnythingCore
import CoreGraphics
import CoreText
import Foundation
import Testing

@Suite("Reproducible Corpus Benchmarks", .serialized)
struct SearchBenchmarkTests {
    @Test("Incremental filename search meets < 50 ms p95 over >= 5,500-file synthetic corpus")
    func incrementalFilenameSearchLatencyBenchmark() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("AnythingBenchFilename-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let corpusDir = tempRoot.appendingPathComponent("Corpus", isDirectory: true)
        let snapshotURL = tempRoot.appendingPathComponent("bench-snapshot.json")
        let createdFiles = try buildSyntheticCorpus(at: corpusDir)
        #expect(createdFiles >= 5_500)

        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: corpusDir.path)],
            exclusions: ExclusionRules()
        )
        await engine.rebuildIndex()

        let indexedCount = await engine.entryCount()
        #expect(indexedCount >= 5_500)

        let queries = [
            "a", "ap", "app",
            "xm", "xmxq", "xmxqwd",
            "alpha", "ext:swift manager",
            "项目", "am"
        ]

        // Warmup pass
        for raw in queries {
            _ = await engine.search(SearchQuery(rawText: raw, maxResults: 100))
        }

        let clock = ContinuousClock()
        var samplesMs: [Double] = []
        samplesMs.reserveCapacity(queries.count * 3)
        var maxByQuery: [String: Double] = [:]

        for _ in 0..<3 {
            for raw in queries {
                let start = clock.now
                let results = await engine.search(SearchQuery(rawText: raw, maxResults: 100))
                let elapsedMs = durationMilliseconds(clock.now - start)
                samplesMs.append(elapsedMs)
                maxByQuery[raw] = max(maxByQuery[raw] ?? 0, elapsedMs)
                #expect(!results.isEmpty)
            }
        }

        let metrics = computeLatencyMetrics(samplesMs)
        let breakdown = queries.map { "\($0)=\(String(format: "%.2f", maxByQuery[$0] ?? 0))ms" }.joined(separator: ", ")
        print(
            "[Benchmark] Filename Search (corpus=\(indexedCount), queries=\(samplesMs.count)): " +
            "p50=\(String(format: "%.3f", metrics.p50))ms " +
            "p95=\(String(format: "%.3f", metrics.p95))ms " +
            "max=\(String(format: "%.3f", metrics.max))ms | maxByQuery: [\(breakdown)]"
        )

        #expect(metrics.p95 < 50.0)
    }

    @Test("Scoped content search and Task.cancel responsiveness over >= 5,500-file corpus")
    func scopedContentSearchAndCancellationBenchmark() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("AnythingBenchContent-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let corpusDir = tempRoot.appendingPathComponent("Corpus", isDirectory: true)
        let snapshotURL = tempRoot.appendingPathComponent("bench-content-snapshot.json")
        let createdFiles = try buildSyntheticCorpus(at: corpusDir)
        #expect(createdFiles >= 5_500)

        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: corpusDir.path)],
            exclusions: ExclusionRules()
        )
        await engine.rebuildIndex()

        let indexedCount = await engine.entryCount()
        #expect(indexedCount >= 5_500)

        let scopedQuery = SearchQuery(
            rawText: "ext:md,json benchmark_scoped_needle_7",
            searchContent: true,
            maxResults: 50
        )

        // Warmup
        _ = await engine.searchContent(scopedQuery)

        let clock = ContinuousClock()
        var scopedSamplesMs: [Double] = []
        var lastResults: [SearchResult] = []
        for _ in 0..<3 {
            let start = clock.now
            lastResults = await engine.searchContent(scopedQuery)
            scopedSamplesMs.append(durationMilliseconds(clock.now - start))
        }

        let scopedMetrics = computeLatencyMetrics(scopedSamplesMs)
        print(
            "[Benchmark] Scoped Content Search (ext:md,json, corpus=\(indexedCount), hits=\(lastResults.count)): " +
            "p50=\(String(format: "%.3f", scopedMetrics.p50))ms " +
            "p95=\(String(format: "%.3f", scopedMetrics.p95))ms " +
            "max=\(String(format: "%.3f", scopedMetrics.max))ms"
        )

        #expect(!lastResults.isEmpty)
        #expect(lastResults.allSatisfy { $0.matchKind == .contentMatch })
        #expect(lastResults.allSatisfy { $0.entry.extLower == "md" || $0.entry.extLower == "json" })
        #expect(lastResults.allSatisfy { $0.matchedSnippet != nil && $0.contentSnippet != nil })

        // Verify programmatic PDFs inside corpus are searchable
        let pdfResults = await engine.searchContent(
            SearchQuery(rawText: "ext:pdf pdf_benchmark_marker", searchContent: true, maxResults: 25)
        )
        #expect(!pdfResults.isEmpty)
        #expect(pdfResults.allSatisfy { $0.contentSnippet?.pageNumber != nil })

        // Broad content search cancellation check
        let broadTask = Task {
            await engine.searchContent(
                SearchQuery(rawText: "never_matched_benchmark_cancel_token", searchContent: true, maxResults: 100)
            )
        }
        try await Task.sleep(for: .milliseconds(2))
        let cancelStart = clock.now
        broadTask.cancel()
        let cancelledResults = await broadTask.value
        let cancelLatencyMs = durationMilliseconds(clock.now - cancelStart)

        print(
            "[Benchmark] Broad Content Search Cancel Latency: " +
            "\(String(format: "%.3f", cancelLatencyMs))ms (returned \(cancelledResults.count) results)"
        )

        #expect(cancelLatencyMs < 500.0)
        #expect(cancelledResults.isEmpty)
    }

    @Test("CompactFolderIndex 50,000-entry memory footprint (< 120 B/entry, < 6 MB) and search p95 (< 50 ms)")
    func compactIndexMemoryAndSearchParityBenchmark() throws {
        let totalCount = 50_000
        let root = "/Users/benchmark/Workspace/EnterpriseSuite"
        let basePrefix = root + "/"

        // Simulate ~1:25 directory-to-file ratio (~2,000 unique directories), ~7% Chinese pinyin, ~90B average path
        let dirCount = 2_000
        var dirPaths: [String] = []
        dirPaths.reserveCapacity(dirCount)
        for d in 0..<dirCount {
            let group = d / 100
            let mod = (d / 10) % 10
            let leaf = d % 10
            dirPaths.append(String(format: "Modules/Domain_%02d/Service_%d/SubLayer_%d", group, mod, leaf))
        }

        let chineseSpecs: [(stem: String, initials: String, full: String)] = [
            ("项目需求文档", "xmxqwd", "xiangmuxuqiuwendang"),
            ("系统架构设计", "xtjgsj", "xitongjiagousheji"),
            ("财务对账报表", "cwdzbb", "caiwuduizhangbaobiao"),
            ("产品发布计划", "cpfbjh", "chanpinfabujihua"),
            ("客户服务手册", "khfwsc", "kehufuwushouce")
        ]
        let asciiStems = [
            "application_manager", "network_router", "storage_engine",
            "index_builder", "query_planner", "metrics_collector",
            "auth_middleware", "cache_controller", "worker_scheduler", "config_loader"
        ]
        let extensions = ["swift", "md", "json", "txt", "py", "ts", "yml", "pdf"]

        var entries: [FileEntry] = []
        entries.reserveCapacity(totalCount)
        var totalPathBytes = 0

        for i in 0..<totalCount {
            let relDir = dirPaths[i % dirCount]
            let isDirectory = (i < dirCount)
            let isChinese = (!isDirectory && (i % 100) < 7)
            let ext = extensions[i % extensions.count]

            let name: String
            let pinyinInitials: String
            let pinyinFull: String
            if isDirectory {
                name = String(format: "dir_node_%04d", i)
                pinyinInitials = ""
                pinyinFull = ""
            } else if isChinese {
                let spec = chineseSpecs[i % chineseSpecs.count]
                name = "\(spec.stem)_\(i).\(ext)"
                pinyinInitials = spec.initials
                pinyinFull = spec.full
            } else {
                let stem = asciiStems[i % asciiStems.count]
                name = "\(stem)_\(i).\(ext)"
                pinyinInitials = ""
                pinyinFull = ""
            }

            let relPath = "\(relDir)/\(name)"
            let fullPath = basePrefix + relPath
            totalPathBytes += fullPath.utf8.count
            let nameLower = StringNormalization.precomposedLower(name)
            let relLower = StringNormalization.precomposedLower(relPath)

            entries.append(
                FileEntry(
                    normalizedPath: fullPath,
                    name: name,
                    nameLower: nameLower,
                    extLower: isDirectory ? "" : ext,
                    pinyinInitials: pinyinInitials,
                    pinyinFull: pinyinFull,
                    isDirectory: isDirectory,
                    isHidden: false,
                    size: isDirectory ? 0 : UInt64((i * 257) % 1_048_576),
                    modifiedAt: Double(1_710_000_000 + i),
                    isDataless: false,
                    relativePathLower: relLower
                )
            )
        }

        let compactIndex = CompactFolderIndex.fromEntries(entries, basePrefix: basePrefix)
        #expect(compactIndex.liveCount == totalCount)
        #expect(compactIndex.base.customOverrides.isEmpty)

        let compactBytes = compactIndex.base.estimatedMemoryBytes
        let compactBytesPerEntry = Double(compactBytes) / Double(totalCount)
        let compactMB = Double(compactBytes) / (1024.0 * 1024.0)

        // Conservative heap estimate for legacy [FileEntry] (struct stride + non-small String heap allocations > 15B)
        func estimatedHeapStringBytes(_ s: String) -> Int {
            let n = s.utf8.count
            return n > 15 ? (32 + ((n + 15) & ~15)) : 0
        }
        var legacyEstimatedBytes = entries.count * MemoryLayout<FileEntry>.stride
        for e in entries {
            legacyEstimatedBytes += estimatedHeapStringBytes(e.path)
            legacyEstimatedBytes += estimatedHeapStringBytes(e.name)
            legacyEstimatedBytes += estimatedHeapStringBytes(e.nameLower)
            if let rel = e.relativePathLower {
                legacyEstimatedBytes += estimatedHeapStringBytes(rel)
            }
            legacyEstimatedBytes += estimatedHeapStringBytes(e.pinyinInitials)
            legacyEstimatedBytes += estimatedHeapStringBytes(e.pinyinFull)
        }
        let legacyBytesPerEntry = Double(legacyEstimatedBytes) / Double(totalCount)
        let legacyMB = Double(legacyEstimatedBytes) / (1024.0 * 1024.0)
        let reductionRatio = legacyBytesPerEntry / max(1.0, compactBytesPerEntry)
        let avgPathBytes = Double(totalPathBytes) / Double(totalCount)

        let scorer = SearchScorer()
        let compactBuckets = [compactIndex]
        let queries = [
            "app", "application_manager", "router",
            "xmxqwd", "xtjgsj", "项目",
            "ext:swift manager", "service_3/sublayer_5",
            "am", "query_planner_42"
        ]

        // Warmup + parity check on a representative query
        for raw in queries {
            _ = scorer.score(compactBuckets: compactBuckets, query: SearchQuery(rawText: raw, maxResults: 100))
        }
        let parityQuery = SearchQuery(rawText: "ext:swift application_manager", maxResults: 100)
        let compactParity = scorer.score(compactBuckets: compactBuckets, query: parityQuery)
        let legacyParity = scorer.score(buckets: [entries], query: parityQuery)
        #expect(compactParity.count == legacyParity.count)
        for i in 0..<min(compactParity.count, legacyParity.count) {
            #expect(compactParity[i].entry == legacyParity[i].entry)
            #expect(compactParity[i].matchKind == legacyParity[i].matchKind)
            #expect(abs(compactParity[i].score - legacyParity[i].score) < 1e-9)
        }

        let clock = ContinuousClock()
        var samplesMs: [Double] = []
        samplesMs.reserveCapacity(queries.count * 3)
        for _ in 0..<3 {
            for raw in queries {
                let start = clock.now
                let results = scorer.score(compactBuckets: compactBuckets, query: SearchQuery(rawText: raw, maxResults: 100))
                samplesMs.append(durationMilliseconds(clock.now - start))
                #expect(!results.isEmpty)
            }
        }

        let metrics = computeLatencyMetrics(samplesMs)
        print(
            "[Benchmark] CompactFolderIndex (entries=\(totalCount), avgPath=\(String(format: "%.1f", avgPathBytes))B): " +
            "compact=\(String(format: "%.2f", compactMB))MB (\(String(format: "%.1f", compactBytesPerEntry)) B/entry) " +
            "vs legacyEst=\(String(format: "%.2f", legacyMB))MB (\(String(format: "%.1f", legacyBytesPerEntry)) B/entry) " +
            "[\(String(format: "%.2f", reductionRatio))x smaller] | " +
            "search p50=\(String(format: "%.3f", metrics.p50))ms " +
            "p95=\(String(format: "%.3f", metrics.p95))ms " +
            "max=\(String(format: "%.3f", metrics.max))ms"
        )

        #expect(compactBytesPerEntry < 120.0)
        #expect(compactMB < 6.0)
        #if DEBUG
        // Debug (-Onone) disables inlining and bounds-check elimination across 50,000 records.
        #expect(metrics.p95 < 250.0)
        #else
        #expect(metrics.p95 < 50.0)
        #endif
    }

    // MARK: - Deterministic Corpus Generator

    private func buildSyntheticCorpus(at root: URL) throws -> Int {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let deptCount = 40
        let filesPerDept = 140 // 40 * 140 = 5,600 files
        var totalFiles = 0

        let samplePDF = makeProgrammaticPDF(pages: [
            "Page 1: Anything Benchmark Corpus PDF pdf_benchmark_marker alpha_section",
            "Page 2: 中文需求文档 合成语料库测试 pdf_page2_marker"
        ])
        let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01])
        let zipHeader = Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00])
        let binBlob = Data([0x7F, 0x45, 0x4C, 0x46, 0x00, 0x01, 0x02, 0x03])

        for deptIdx in 0..<deptCount {
            let deptName = String(format: "dept_%02d", deptIdx)
            let deptURL = root.appendingPathComponent(deptName, isDirectory: true)
            let nestedURL = deptURL.appendingPathComponent("nested", isDirectory: true)
            try fm.createDirectory(at: nestedURL, withIntermediateDirectories: true)

            for localIdx in 0..<filesPerDept {
                let globalIdx = deptIdx * filesPerDept + localIdx
                let bucket = localIdx % 10
                let targetDir = (localIdx % 3 == 0) ? nestedURL : deptURL

                let filename: String
                let payload: Data

                switch bucket {
                case 0:
                    filename = "项目需求文档_\(globalIdx).md"
                    let needleTag = "benchmark_scoped_needle_\((globalIdx / 10) % 25)"
                    payload = Data("# 项目需求文档 \(globalIdx)\n\ncommon_corpus_token \(needleTag)\n".utf8)
                case 1:
                    filename = "财务报表_\(globalIdx).json"
                    let needleTag = "benchmark_scoped_needle_\((globalIdx / 10) % 25)"
                    payload = Data("{\"id\": \(globalIdx), \"tag\": \"\(needleTag)\", \"common\": \"common_corpus_token\"}\n".utf8)
                case 2:
                    filename = "系统架构设计_\(globalIdx).txt"
                    payload = Data("系统架构设计文档 #\(globalIdx)\ncommon_corpus_token architecture notes\n".utf8)
                case 3:
                    filename = "ApplicationManager_\(globalIdx).swift"
                    payload = Data("struct ApplicationManager_\(globalIdx) {\n    let tag = \"common_corpus_token\"\n}\n".utf8)
                case 4:
                    filename = "module_alpha_\(globalIdx).py"
                    payload = Data("def run_\(globalIdx)():\n    return \"common_corpus_token\"\n".utf8)
                case 5:
                    if localIdx == 5 && deptIdx < 20 {
                        filename = "manual_\(globalIdx).pdf"
                        payload = samplePDF
                    } else {
                        filename = "notes_overview_\(globalIdx).txt"
                        payload = Data("Overview item \(globalIdx) with common_corpus_token\n".utf8)
                    }
                case 6:
                    filename = "asset_\(globalIdx).png"
                    payload = pngHeader
                case 7:
                    filename = "bundle_\(globalIdx).zip"
                    payload = zipHeader
                case 8:
                    filename = "payload_\(globalIdx).bin"
                    payload = binBlob
                default:
                    if globalIdx % 5 == 0 {
                        filename = ".hidden_config_\(globalIdx).json"
                        payload = Data("{\"hidden\": true, \"id\": \(globalIdx)}\n".utf8)
                    } else {
                        filename = "changelog_\(globalIdx).md"
                        payload = Data("## Release \(globalIdx)\nUpdated component\n".utf8)
                    }
                }

                let fileURL = targetDir.appendingPathComponent(filename)
                try payload.write(to: fileURL)
                totalFiles += 1
            }
        }

        return totalFiles
    }

    private func makeProgrammaticPDF(pages: [String]) -> Data {
        let data = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return Data()
        }

        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 14, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font
        ]

        for pageText in pages {
            context.beginPDFPage(nil)
            let attrString = NSAttributedString(string: pageText, attributes: attributes)
            let framesetter = CTFramesetterCreateWithAttributedString(attrString)
            let textRect = CGRect(x: 40, y: 40, width: 532, height: 712)
            let path = CGPath(rect: textRect, transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
            CTFrameDraw(frame, context)
            context.endPDFPage()
        }

        context.closePDF()
        return data as Data
    }

    private func durationMilliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000.0 + Double(components.attoseconds) / 1_000_000_000_000_000.0
    }

    private func computeLatencyMetrics(_ samples: [Double]) -> (p50: Double, p95: Double, max: Double) {
        let sorted = samples.sorted()
        guard !sorted.isEmpty else { return (0, 0, 0) }
        let p50Idx = Int(Double(sorted.count - 1) * 0.50)
        let p95Idx = Int(ceil(Double(sorted.count - 1) * 0.95))
        return (sorted[p50Idx], sorted[min(p95Idx, sorted.count - 1)], sorted.last ?? 0)
    }
}
