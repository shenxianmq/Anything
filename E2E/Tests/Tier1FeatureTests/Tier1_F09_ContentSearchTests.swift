import AnythingCore
import E2ETestSupport
import Foundation
import XCTest

final class Tier1_F09_ContentSearchTests: XCTestCase {
    func testMatchesPlainTextFileContent() async throws {
        let ws = try FixtureWorkspace(name: "f09-txt")
        defer { ws.cleanup() }

        let url = try ws.writeText("notes.txt", content: "Header\nquantum_flux_token active\nFooter")
        let entry = FileEntry(path: url.path, name: "notes.txt", size: 40, modifiedAt: 1)

        let scanner = ContentScanner()
        let results = await scanner.scan(entries: [entry], query: "quantum_flux_token", maxResults: 20)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.entry.name, "notes.txt")
        XCTAssertTrue(results.first?.matchedSnippet?.contains("quantum_flux_token") == true)
    }

    func testMatchesSourceCodeFileContent() async throws {
        let ws = try FixtureWorkspace(name: "f09-code")
        defer { ws.cleanup() }

        let swiftURL = try ws.writeText("Engine.swift", content: "func run() { dispatchVectorAlpha() }")
        let pyURL = try ws.writeText("helper.py", content: "def helper():\n    return 'dispatchVectorAlpha'")
        let entries = [
            FileEntry(path: swiftURL.path, name: "Engine.swift", size: 36, modifiedAt: 1),
            FileEntry(path: pyURL.path, name: "helper.py", size: 46, modifiedAt: 1)
        ]

        let results = await ContentScanner().scan(entries: entries, query: "dispatchVectorAlpha", maxResults: 20)
        XCTAssertEqual(Set(results.map(\.entry.name)), ["Engine.swift", "helper.py"])
        XCTAssertTrue(results.allSatisfy { !($0.matchedSnippet ?? "").isEmpty })
    }

    func testMatchesMarkdownFileContent() async throws {
        let ws = try FixtureWorkspace(name: "f09-md")
        defer { ws.cleanup() }

        let mdURL = try ws.writeText("Architecture.md", content: "# Overview\n## Pinyin Pipeline\nFast index-time initials.")
        let entry = FileEntry(path: mdURL.path, name: "Architecture.md", size: 55, modifiedAt: 1)

        let results = await ContentScanner().scan(entries: [entry], query: "Pinyin Pipeline", maxResults: 20)
        XCTAssertEqual(results.map(\.entry.name), ["Architecture.md"])
        XCTAssertTrue(results.first?.matchedSnippet?.contains("Pinyin Pipeline") == true)
    }

    func testMatchesJSONFileContent() async throws {
        let ws = try FixtureWorkspace(name: "f09-json")
        defer { ws.cleanup() }

        let jsonURL = try ws.writeText("manifest.json", content: "{\"service\":\"anything-core\",\"version\":1}")
        let entry = FileEntry(path: jsonURL.path, name: "manifest.json", size: 39, modifiedAt: 1)

        let results = await ContentScanner().scan(entries: [entry], query: "anything-core", maxResults: 20)
        XCTAssertEqual(results.map(\.entry.name), ["manifest.json"])
        XCTAssertTrue(results.first?.matchedSnippet?.contains("anything-core") == true)
    }

    func testMatchesProgrammaticPDFContent() async throws {
        let ws = try FixtureWorkspace(name: "f09-pdf")
        defer { ws.cleanup() }

        let pdfData = try ProgrammaticPDFBuilder.buildPDF(pages: [
            "QuarterlyBudgetAudit2026 中文内容 Summary"
        ])
        let pdfURL = try ws.writeData("Audit2026.pdf", data: pdfData)
        let entry = FileEntry(path: pdfURL.path, name: "Audit2026.pdf", size: UInt64(pdfData.count), modifiedAt: 1)

        let scanner = ContentScanner()
        let asciiHits = await scanner.scan(entries: [entry], query: "QuarterlyBudgetAudit2026", maxResults: 10)
        let cjkHits = await scanner.scan(entries: [entry], query: "中文内容", maxResults: 10)

        XCTAssertEqual(asciiHits.map(\.entry.name), ["Audit2026.pdf"])
        XCTAssertFalse((asciiHits.first?.matchedSnippet ?? "").isEmpty)
        XCTAssertEqual(cjkHits.map(\.entry.name), ["Audit2026.pdf"])
        XCTAssertFalse((cjkHits.first?.matchedSnippet ?? "").isEmpty)
    }

    func testContentSearchRespectsMaxResults() async throws {
        let ws = try FixtureWorkspace(name: "f09-max")
        defer { ws.cleanup() }

        var entries: [FileEntry] = []
        for i in 0..<20 {
            let url = try ws.writeText("file_\(i).txt", content: "common_needle line \(i)")
            entries.append(FileEntry(path: url.path, name: "file_\(i).txt", size: 22, modifiedAt: 1))
        }

        let results = await ContentScanner().scan(entries: entries, query: "common_needle", maxResults: 5)
        XCTAssertLessThanOrEqual(results.count, 5)
        XCTAssertGreaterThan(results.count, 0)
    }
}
