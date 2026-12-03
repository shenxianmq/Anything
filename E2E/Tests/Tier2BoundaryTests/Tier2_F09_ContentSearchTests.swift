import AnythingCore
import E2ETestSupport
import Foundation
import XCTest

final class Tier2_F09_ContentSearchTests: XCTestCase {
    func testUnsupportedBinaryExtensionsSkipped() async throws {
        let ws = try FixtureWorkspace(name: "t2-f09-unsupported")
        defer { ws.cleanup() }

        let payload = Data("NEEDLE_STRING_UNSUPPORTED".utf8)
        let entries = try ["a.png", "b.jpg", "c.zip", "d.bin"].map { name -> FileEntry in
            let url = try ws.writeData(name, data: payload)
            return FileEntry(path: url.path, name: name, size: UInt64(payload.count), modifiedAt: 1)
        }

        let results = await ContentScanner().scan(entries: entries, query: "NEEDLE_STRING_UNSUPPORTED", maxResults: 10)
        XCTAssertTrue(results.isEmpty, "Unsupported extensions must be skipped by ContentScanner")
    }

    func testNulByteBinaryPayloadInTxtFileSkipped() async throws {
        let ws = try FixtureWorkspace(name: "t2-f09-nul")
        defer { ws.cleanup() }

        var payload = Data([0x00, 0x00, 0x00, 0x00])
        payload.append(Data("NEEDLE_STRING_BINARY".utf8))
        let url = try ws.writeData("fake.txt", data: payload)
        let entry = FileEntry(path: url.path, name: "fake.txt", size: UInt64(payload.count), modifiedAt: 1)

        let results = await ContentScanner().scan(entries: [entry], query: "NEEDLE_STRING_BINARY", maxResults: 10)
        XCTAssertTrue(results.isEmpty, "NUL-byte binary payload inside .txt must be skipped")
    }

    func testCorruptZeroBytePDFSkippedWithoutCrash() async throws {
        let ws = try FixtureWorkspace(name: "t2-f09-badpdf")
        defer { ws.cleanup() }

        let zeroURL = try ws.writeData("broken.pdf", data: Data())
        let garbageURL = try ws.writeData("garbage.pdf", data: Data("NOT_A_PDF_HEADER".utf8))
        let goodData = try ProgrammaticPDFBuilder.buildPDF(pages: ["VALID_PDF_MARKER"])
        let goodURL = try ws.writeData("good.pdf", data: goodData)

        let entries = [
            FileEntry(path: zeroURL.path, name: "broken.pdf", size: 0, modifiedAt: 1),
            FileEntry(path: garbageURL.path, name: "garbage.pdf", size: 16, modifiedAt: 1),
            FileEntry(path: goodURL.path, name: "good.pdf", size: UInt64(goodData.count), modifiedAt: 1)
        ]

        let results = await ContentScanner().scan(entries: entries, query: "VALID_PDF_MARKER", maxResults: 10)
        XCTAssertEqual(results.map(\.entry.name), ["good.pdf"])
    }

    func testOversizedFileSkippedBySizeGuard() async throws {
        let ws = try FixtureWorkspace(name: "t2-f09-oversize")
        defer { ws.cleanup() }

        let fileURL = try ws.writeData("huge.txt", data: Data())
        let handle = try FileHandle(forWritingTo: fileURL)
        let offset: UInt64 = 64 * 1024 * 1024
        try handle.truncate(atOffset: offset)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("OVERSIZED_NEEDLE_999".utf8))
        try handle.close()

        let entry = FileEntry(path: fileURL.path, name: "huge.txt", size: offset + 20, modifiedAt: 1)
        let results = await ContentScanner().scan(entries: [entry], query: "OVERSIZED_NEEDLE_999", maxResults: 10)
        XCTAssertTrue(results.isEmpty, "Oversized files must be skipped by size guard")
    }

    func testCancellationStopsScanPromptly() async throws {
        let ws = try FixtureWorkspace(name: "t2-f09-cancel")
        defer { ws.cleanup() }

        let chunk = String(repeating: "alpha beta gamma delta epsilon zeta eta theta\n", count: 2_000)
        var entries: [FileEntry] = []
        for i in 0..<500 {
            let url = try ws.writeText("bulk_\(i).txt", content: chunk)
            entries.append(FileEntry(path: url.path, name: "bulk_\(i).txt", size: UInt64(chunk.utf8.count), modifiedAt: 1))
        }

        let scanner = ContentScanner()
        let start = ContinuousClock.now
        let task = Task {
            await scanner.scan(entries: entries, query: "NEVER_MATCHING_SENTINEL_XYZ", maxResults: 10)
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
        task.cancel()
        _ = await task.value
        let elapsed = ContinuousClock.now - start
        let elapsedMs = Double(elapsed.components.seconds) * 1_000.0 + Double(elapsed.components.attoseconds) / 1e15
        XCTAssertLessThan(elapsedMs, 1_500.0, "Cancelled ContentScanner took too long: \(elapsedMs) ms")
    }

    func testCaseInsensitiveContentMatching() async throws {
        let ws = try FixtureWorkspace(name: "t2-f09-case")
        defer { ws.cleanup() }

        let url = try ws.writeText("note.md", content: "Powered by AnythingEngine core")
        let entry = FileEntry(path: url.path, name: "note.md", size: 30, modifiedAt: 1)

        let results = await ContentScanner().scan(entries: [entry], query: "anythingengine", maxResults: 10)
        XCTAssertEqual(results.map(\.entry.name), ["note.md"])
    }

    func testMultiPagePDFExtractsMatchFromPageThree() async throws {
        let ws = try FixtureWorkspace(name: "t2-f09-multipage")
        defer { ws.cleanup() }

        let pdfData = try ProgrammaticPDFBuilder.buildPDF(pages: [
            "Page 1 introduction text",
            "Page 2 background text",
            "Page 3 contains PAGE_THREE_MARKER target",
            "Page 4 appendix text"
        ])
        let url = try ws.writeData("multipage.pdf", data: pdfData)
        let entry = FileEntry(path: url.path, name: "multipage.pdf", size: UInt64(pdfData.count), modifiedAt: 1)

        let results = await ContentScanner().scan(entries: [entry], query: "PAGE_THREE_MARKER", maxResults: 10)
        XCTAssertEqual(results.map(\.entry.name), ["multipage.pdf"])
        let hit = try XCTUnwrap(results.first)
        XCTAssertTrue(hit.matchedSnippet?.contains("PAGE_THREE_MARKER") == true)
        if let page = hit.contentSnippet?.pageNumber {
            XCTAssertEqual(page, 3)
        }
    }
}
