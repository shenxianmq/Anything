import CoreGraphics
import CoreText
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import AnythingCore

final class ContentScannerTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AnythingContentTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory, FileManager.default.fileExists(atPath: tempDirectory.path) {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        try super.tearDownWithError()
    }

    func testSupportedContentTypesStrictAllowlist() {
        XCTAssertEqual(SupportedContentTypes.category(forExtension: "txt"), .plainText)
        XCTAssertEqual(SupportedContentTypes.category(forExtension: " .TXT "), .plainText)
        XCTAssertEqual(SupportedContentTypes.category(forExtension: "log"), .plainText)
        XCTAssertEqual(SupportedContentTypes.category(forExtension: "swift"), .sourceCode)
        XCTAssertEqual(SupportedContentTypes.category(forExtension: "py"), .sourceCode)
        XCTAssertEqual(SupportedContentTypes.category(forExtension: "ts"), .sourceCode)
        XCTAssertEqual(SupportedContentTypes.category(forExtension: "yaml"), .sourceCode)
        XCTAssertEqual(SupportedContentTypes.category(forExtension: "md"), .markdown)
        XCTAssertEqual(SupportedContentTypes.category(forExtension: "MARKDOWN"), .markdown)
        XCTAssertEqual(SupportedContentTypes.category(forExtension: "json"), .json)
        XCTAssertEqual(SupportedContentTypes.category(forExtension: "jsonl"), .json)
        XCTAssertEqual(SupportedContentTypes.category(forExtension: "pdf"), .pdf)
        XCTAssertEqual(SupportedContentTypes.category(forFilename: "report.v2.PDF"), .pdf)

        // Empty and extensionless names must be rejected
        XCTAssertNil(SupportedContentTypes.category(forExtension: ""))
        XCTAssertNil(SupportedContentTypes.category(forExtension: "   "))
        XCTAssertNil(SupportedContentTypes.category(forExtension: "."))
        XCTAssertNil(SupportedContentTypes.category(forFilename: "Makefile"))
        XCTAssertNil(SupportedContentTypes.category(forFilename: ".env"))
        XCTAssertNil(SupportedContentTypes.category(forFilename: "README."))

        // Unsupported formats must be rejected
        for ext in ["png", "jpg", "jpeg", "gif", "zip", "gz", "docx", "xlsx", "bin", "dmg", "mp3", "mp4", "sqlite", "exe"] {
            XCTAssertNil(SupportedContentTypes.category(forExtension: ext), "Expected \(ext) to be unsupported")
        }
        XCTAssertNil(SupportedContentTypes.category(forFilename: "archive.tar.gz"))

        let dirEntry = FileEntry(path: "/tmp/notes.txt", name: "notes.txt", isDirectory: true)
        XCTAssertNil(SupportedContentTypes.category(for: dirEntry))
    }

    func testScanMatchesAllFiveSupportedCategoriesIncludingMultiPagePDFAndUTF16() async throws {
        let txtURL = tempDirectory.appendingPathComponent("notes.txt")
        let swiftURL = tempDirectory.appendingPathComponent("Worker.swift")
        let mdURL = tempDirectory.appendingPathComponent("design.md")
        let jsonURL = tempDirectory.appendingPathComponent("config.json")
        let pdfURL = tempDirectory.appendingPathComponent("manual.pdf")
        let utf16URL = tempDirectory.appendingPathComponent("utf16_notes.txt")

        try Data("line one\nline two\nfindable unified_needle on line three\nline four\n".utf8).write(to: txtURL)
        try Data("struct Worker {\n    let tag = \"UNIFIED_NEEDLE\"\n}\n".utf8).write(to: swiftURL)
        try Data("# 设计规范\n\n包含 unified_needle 关键词。\n".utf8).write(to: mdURL)
        try Data("{\"service\": \"anything\", \"token\": \"unified_needle\"}\n".utf8).write(to: jsonURL)

        let pdfData = makePDF(pages: [
            "Page 1: Anything Direct PDF Scan ASCII Token alpha_page1 unified_needle",
            "Page 2: 项目需求文档 中文内容检索测试 keyword_page2 unified_needle"
        ])
        try pdfData.write(to: pdfURL)

        var utf16Data = Data([0xFF, 0xFE])
        utf16Data.append(try XCTUnwrap("UTF16 line\nunified_needle in utf16".data(using: .utf16LittleEndian)))
        try utf16Data.write(to: utf16URL)

        let entries = [txtURL, swiftURL, mdURL, jsonURL, pdfURL, utf16URL].map { url in
            FileEntry(path: url.path, name: url.lastPathComponent)
        }

        let scanner = ContentScanner()
        let results = await scanner.scan(entries: entries, query: "unified_needle", maxResults: 20)
        XCTAssertEqual(results.count, 6)

        for result in results {
            XCTAssertEqual(result.matchKind, .contentMatch)
            XCTAssertNotNil(result.matchedSnippet)
            XCTAssertEqual(result.matchedSnippet, result.contentSnippet?.snippet)
        }

        let txtResult = try XCTUnwrap(results.first { $0.entry.path == txtURL.path })
        XCTAssertEqual(txtResult.contentSnippet?.lineNumber, 3)
        XCTAssertNil(txtResult.contentSnippet?.pageNumber)
        XCTAssertTrue(txtResult.matchedSnippet?.contains("unified_needle") == true)

        let pdfResult = try XCTUnwrap(results.first { $0.entry.path == pdfURL.path })
        XCTAssertEqual(pdfResult.contentSnippet?.pageNumber, 1)
        XCTAssertNil(pdfResult.contentSnippet?.lineNumber)

        // CJK PDF page 2 lookup
        let cjkPDFResults = await scanner.scan(entries: [FileEntry(path: pdfURL.path, name: pdfURL.lastPathComponent)], query: "中文内容检索测试", maxResults: 5)
        XCTAssertEqual(cjkPDFResults.count, 1)
        XCTAssertEqual(cjkPDFResults.first?.contentSnippet?.pageNumber, 2)

        // Cross-page multi-term AND lookup in PDF
        let crossPageResults = await scanner.scan(
            entries: [FileEntry(path: pdfURL.path, name: pdfURL.lastPathComponent)],
            query: "alpha_page1 keyword_page2",
            maxResults: 5
        )
        XCTAssertEqual(crossPageResults.count, 1)
        XCTAssertEqual(crossPageResults.first?.matchKind, .contentMatch)
        XCTAssertEqual(crossPageResults.first?.contentSnippet?.pageNumber, 1)
    }

    func testUnsupportedExtensionsAndDisguisedBinariesAreSkipped() async throws {
        let pngURL = tempDirectory.appendingPathComponent("image.png")
        let zipURL = tempDirectory.appendingPathComponent("archive.zip")
        let docxURL = tempDirectory.appendingPathComponent("document.docx")
        let binURL = tempDirectory.appendingPathComponent("blob.bin")
        let noExtURL = tempDirectory.appendingPathComponent("README")
        let nulPrefixTxtURL = tempDirectory.appendingPathComponent("fake_prefix.txt")
        let nulTailSwiftURL = tempDirectory.appendingPathComponent("fake_tail.swift")
        let fakePDFURL = tempDirectory.appendingPathComponent("disguised.pdf")

        let payload = Data("secret_binary_needle_123".utf8)
        try payload.write(to: pngURL)
        try payload.write(to: zipURL)
        try payload.write(to: docxURL)
        try payload.write(to: binURL)
        try payload.write(to: noExtURL)
        try payload.write(to: fakePDFURL)

        var nulPrefix = Data("secret_binary_needle_123".utf8)
        nulPrefix.append(0x00)
        nulPrefix.append(Data("more bytes".utf8))
        try nulPrefix.write(to: nulPrefixTxtURL)

        // NUL byte after the 8192-byte prefix
        var nulTail = Data(repeating: UInt8(ascii: "a"), count: 9000)
        nulTail.append(Data("\nsecret_binary_needle_123\n".utf8))
        nulTail.append(0x00)
        try nulTail.write(to: nulTailSwiftURL)

        let entries = [pngURL, zipURL, docxURL, binURL, noExtURL, nulPrefixTxtURL, nulTailSwiftURL, fakePDFURL].map {
            FileEntry(path: $0.path, name: $0.lastPathComponent)
        }

        let scanner = ContentScanner()
        let results = await scanner.scan(entries: entries, query: "secret_binary_needle_123", maxResults: 20)
        XCTAssertTrue(results.isEmpty)
    }

    func testDatalessEntriesAndOverrideSkipWithoutReadingFile() async throws {
        let fileURL = tempDirectory.appendingPathComponent("icloud_placeholder.txt")
        try Data("cloud_only_needle".utf8).write(to: fileURL)

        // Set explicit past atime/mtime so any read/open would be detectable
        var times = [
            timeval(tv_sec: 1_700_000_000, tv_usec: 0),
            timeval(tv_sec: 1_700_000_000, tv_usec: 0)
        ]
        XCTAssertEqual(utimes(fileURL.path, &times), 0)

        var beforeStat = stat()
        XCTAssertEqual(Darwin.lstat(fileURL.path, &beforeStat), 0)

        let datalessEntry = FileEntry(path: fileURL.path, name: fileURL.lastPathComponent, isDataless: true)
        let defaultScanner = ContentScanner()
        let entryFlagResults = await defaultScanner.scan(entries: [datalessEntry], query: "cloud_only_needle", maxResults: 10)
        XCTAssertTrue(entryFlagResults.isEmpty)

        // Also test runtime datalessOverride when FileEntry.isDataless == false
        let localLookingEntry = FileEntry(path: fileURL.path, name: fileURL.lastPathComponent, isDataless: false)
        let overrideScanner = ContentScanner(
            maxFileSizeBytes: ContentScanner.defaultMaxFileSizeBytes,
            maxConcurrency: 2,
            datalessOverride: { path in path == fileURL.path }
        )
        let overrideResults = await overrideScanner.scan(entries: [localLookingEntry], query: "cloud_only_needle", maxResults: 10)
        XCTAssertTrue(overrideResults.isEmpty)

        var afterStat = stat()
        XCTAssertEqual(Darwin.lstat(fileURL.path, &afterStat), 0)
        XCTAssertEqual(afterStat.st_atimespec.tv_sec, beforeStat.st_atimespec.tv_sec)
        XCTAssertEqual(afterStat.st_atimespec.tv_nsec, beforeStat.st_atimespec.tv_nsec)
    }

    func testOversizedFileGuardAndMaxResultsCap() async throws {
        let smallURL = tempDirectory.appendingPathComponent("small.txt")
        let oversizedURL = tempDirectory.appendingPathComponent("oversized.txt")
        try Data("oversize_guard_needle".utf8).write(to: smallURL)

        var oversizedData = Data("oversize_guard_needle\n".utf8)
        oversizedData.append(Data(repeating: UInt8(ascii: "x"), count: 2048))
        oversizedData.append(Data("\noversize_guard_needle".utf8))
        try oversizedData.write(to: oversizedURL)

        // Note: FileEntry.init defaults size = 0; ContentScanner must still inspect smallURL via lstat
        let smallEntry = FileEntry(path: smallURL.path, name: smallURL.lastPathComponent)
        let oversizedEntry = FileEntry(path: oversizedURL.path, name: oversizedURL.lastPathComponent)

        let boundedScanner = ContentScanner(maxFileSizeBytes: 1024, maxConcurrency: 2, datalessOverride: nil)
        let results = await boundedScanner.scan(entries: [smallEntry, oversizedEntry], query: "oversize_guard_needle", maxResults: 10)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.entry.path, smallURL.path)

        // Verify maxResults cap and 0 limit
        var batchEntries: [FileEntry] = []
        for idx in 0..<5 {
            let url = tempDirectory.appendingPathComponent("batch_\(idx).txt")
            try Data("cap_token_value".utf8).write(to: url)
            batchEntries.append(FileEntry(path: url.path, name: url.lastPathComponent))
        }

        let zeroResults = await boundedScanner.scan(entries: batchEntries, query: "cap_token_value", maxResults: 0)
        XCTAssertTrue(zeroResults.isEmpty)

        let capped = await boundedScanner.scan(entries: batchEntries, query: "cap_token_value", maxResults: 2)
        XCTAssertEqual(capped.count, 2)
    }

    func testFileIndexEngineSearchContentFiltersAndTaskCancellation() async throws {
        let snapshotURL = tempDirectory.appendingPathComponent("engine-content-snapshot.json")
        let docsDir = tempDirectory.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        let mdURL = docsDir.appendingPathComponent("spec.md")
        let jsonURL = docsDir.appendingPathComponent("meta.json")
        let txtURL = docsDir.appendingPathComponent("plain.txt")
        let hiddenURL = docsDir.appendingPathComponent(".hidden_notes.txt")
        let pngURL = docsDir.appendingPathComponent("image.png")

        try Data("filter_target_token in markdown".utf8).write(to: mdURL)
        try Data("{\"key\": \"filter_target_token\"}".utf8).write(to: jsonURL)
        try Data("filter_target_token in txt".utf8).write(to: txtURL)
        try Data("filter_target_token in hidden".utf8).write(to: hiddenURL)
        try Data("filter_target_token in png".utf8).write(to: pngURL)

        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: docsDir.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        // Default excludes hidden and unsupported extensions
        let allVisible = await engine.searchContent(SearchQuery(rawText: "filter_target_token"))
        XCTAssertEqual(Set(allVisible.map(\.entry.name)), ["spec.md", "meta.json", "plain.txt"])

        // extensionFilters
        let mdOnly = await engine.searchContent(SearchQuery(rawText: "filter_target_token", extensionFilters: [".MD"]))
        XCTAssertEqual(mdOnly.map(\.entry.name), ["spec.md"])

        // Inline ext: filtering
        let inlineFiltered = await engine.searchContent(SearchQuery(rawText: "ext:md,json filter_target_token"))
        XCTAssertEqual(Set(inlineFiltered.map(\.entry.name)), ["spec.md", "meta.json"])

        // Extension-only query without content terms returns empty
        let extOnly = await engine.searchContent(SearchQuery(rawText: "ext:md"))
        XCTAssertTrue(extOnly.isEmpty)

        // includeHidden toggle
        let withHidden = await engine.searchContent(SearchQuery(rawText: "filter_target_token", includeHidden: true))
        XCTAssertTrue(withHidden.contains { $0.entry.name == ".hidden_notes.txt" })

        // Cancellation responsiveness over many files
        let bulkDir = tempDirectory.appendingPathComponent("BulkCancel", isDirectory: true)
        try FileManager.default.createDirectory(at: bulkDir, withIntermediateDirectories: true)
        let bulkPayload = Data((String(repeating: "lorem ipsum dolor sit amet\n", count: 800)).utf8)
        var bulkEntries: [FileEntry] = []
        for idx in 0..<240 {
            let url = bulkDir.appendingPathComponent("bulk_\(idx).txt")
            try bulkPayload.write(to: url)
            bulkEntries.append(FileEntry(path: url.path, name: url.lastPathComponent))
        }

        let scanner = ContentScanner()
        let cancelTask = Task {
            await scanner.scan(entries: bulkEntries, query: "never_found_cancel_token", maxResults: 50)
        }
        try await Task.sleep(for: .milliseconds(2))
        let cancelStart = ContinuousClock.now
        cancelTask.cancel()
        let cancelResults = await cancelTask.value
        let elapsed = ContinuousClock.now - cancelStart
        XCTAssertTrue(cancelResults.isEmpty)
        XCTAssertLessThan(elapsed, .milliseconds(500))
    }

    func testScanDoesNotDropHighScoringMatchAfterManyLowerScoringMatches() async throws {
        var entries: [FileEntry] = []
        entries.reserveCapacity(601)

        var weakLines = Array(repeating: "filler line", count: 35)
        weakLines[20] = "line 21 has tokA"
        weakLines[31] = "line 32 has tokB"
        let weakPayload = Data(weakLines.joined(separator: "\n").utf8)

        for idx in 0..<600 {
            let name = String(format: "weak_%04d.txt", idx)
            let url = tempDirectory.appendingPathComponent(name)
            try weakPayload.write(to: url)
            entries.append(FileEntry(path: url.path, name: name, size: UInt64(weakPayload.count)))
        }

        let bestURL = tempDirectory.appendingPathComponent("best_hit.txt")
        let bestPayload = Data("tokA tokB on line 1\n".utf8)
        try bestPayload.write(to: bestURL)
        entries.append(FileEntry(path: bestURL.path, name: "best_hit.txt", size: UInt64(bestPayload.count)))

        let scanner = ContentScanner()
        let results = await scanner.scan(entries: entries, query: "tokA tokB", maxResults: 5)

        XCTAssertEqual(results.count, 5)
        XCTAssertEqual(results.first?.entry.name, "best_hit.txt")
        XCTAssertEqual(results.first?.score ?? 0, 1000.0, accuracy: 0.001)
        XCTAssertEqual(results.first?.contentSnippet?.lineNumber, 1)
    }

    func testUTF32LEBOMCollisionAndUTF16EmbeddedNulAreRejectedWithoutNulLeak() async throws {
        let utf32SpoofURL = tempDirectory.appendingPathComponent("spoof_utf32le.txt")
        var spoofData = Data([0xFF, 0xFE, 0x00, 0x00, 0x00, 0x00])
        spoofData.append(try XCTUnwrap("probe_binary_guard_xyz".data(using: .utf16LittleEndian)))
        try spoofData.write(to: utf32SpoofURL)

        let utf16EmbeddedNulURL = tempDirectory.appendingPathComponent("utf16_embedded_nul.txt")
        var embeddedNulData = Data([0xFF, 0xFE])
        embeddedNulData.append(try XCTUnwrap("prefix\0probe_binary_guard_xyz".data(using: .utf16LittleEndian)))
        try embeddedNulData.write(to: utf16EmbeddedNulURL)

        let utf16BEEmbeddedNulURL = tempDirectory.appendingPathComponent("utf16be_embedded_nul.txt")
        var embeddedBENulData = Data([0xFE, 0xFF])
        embeddedBENulData.append(try XCTUnwrap("prefix\0probe_binary_guard_xyz".data(using: .utf16BigEndian)))
        try embeddedBENulData.write(to: utf16BEEmbeddedNulURL)

        let entries = [utf32SpoofURL, utf16EmbeddedNulURL, utf16BEEmbeddedNulURL].map {
            FileEntry(path: $0.path, name: $0.lastPathComponent)
        }

        let scanner = ContentScanner()
        let results = await scanner.scan(entries: entries, query: "probe_binary_guard_xyz", maxResults: 10)
        XCTAssertTrue(results.isEmpty)
        XCTAssertFalse(results.contains { $0.matchedSnippet?.contains("\0") == true })
    }

    func testUTF8CJKWithIsolatedInvalidByteStillMatchesAndPreservesWindows1252Fallback() async throws {
        let corruptCJKURL = tempDirectory.appendingPathComponent("corrupt_utf8_cjk.txt")
        var cjkData = Data("中文内容第一行\n目标关键词_utf8_resilience\n第三行正常文本\n".utf8)
        cjkData.append(0xFF)
        try cjkData.write(to: corruptCJKURL)

        let cp1252URL = tempDirectory.appendingPathComponent("european_cp1252.txt")
        let cp1252Data = try XCTUnwrap("café résumé naïve".data(using: .windowsCP1252))
        try cp1252Data.write(to: cp1252URL)

        let scanner = ContentScanner()

        let cjkResults = await scanner.scan(
            entries: [FileEntry(path: corruptCJKURL.path, name: corruptCJKURL.lastPathComponent)],
            query: "目标关键词_utf8_resilience",
            maxResults: 5
        )
        XCTAssertEqual(cjkResults.count, 1)
        XCTAssertEqual(cjkResults.first?.contentSnippet?.lineNumber, 2)
        XCTAssertTrue(cjkResults.first?.matchedSnippet?.contains("目标关键词_utf8_resilience") == true)

        let cp1252Results = await scanner.scan(
            entries: [FileEntry(path: cp1252URL.path, name: cp1252URL.lastPathComponent)],
            query: "café",
            maxResults: 5
        )
        XCTAssertEqual(cp1252Results.count, 1)
        XCTAssertTrue(cp1252Results.first?.matchedSnippet?.contains("café") == true)
    }

    func testWindows1252AccentedLetterFollowedByASCIIIsNotMisdecodedAsGB18030() async throws {
        let cp1252WordURL = tempDirectory.appendingPathComponent("cp1252_word.txt")
        let cp1252WordData = try XCTUnwrap("résumé_cp1252_needle".data(using: .windowsCP1252))
        try cp1252WordData.write(to: cp1252WordURL)

        let gb18030Encoding = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        let gb18030URL = tempDirectory.appendingPathComponent("chinese_gb18030.txt")
        let gb18030Data = try XCTUnwrap("中文内容测试_gb18030_needle".data(using: gb18030Encoding))
        try gb18030Data.write(to: gb18030URL)

        let scanner = ContentScanner()

        let cp1252Results = await scanner.scan(
            entries: [FileEntry(path: cp1252WordURL.path, name: cp1252WordURL.lastPathComponent)],
            query: "résumé_cp1252_needle",
            maxResults: 5
        )
        XCTAssertEqual(cp1252Results.count, 1)
        XCTAssertTrue(cp1252Results.first?.matchedSnippet?.contains("résumé_cp1252_needle") == true)

        let gb18030Results = await scanner.scan(
            entries: [FileEntry(path: gb18030URL.path, name: gb18030URL.lastPathComponent)],
            query: "中文内容测试_gb18030_needle",
            maxResults: 5
        )
        XCTAssertEqual(gb18030Results.count, 1)
        XCTAssertTrue(gb18030Results.first?.matchedSnippet?.contains("中文内容测试_gb18030_needle") == true)
    }

    // MARK: - Programmatic PDF Helper (CoreGraphics + CoreText)

    private func makePDF(pages: [String]) -> Data {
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
}
