import AnythingCore
import E2ETestSupport
import Foundation
import XCTest

final class Tier2_F08_ExtensionFilterTests: XCTestCase {
    func testLeadingDotNormalizationInFilter() async throws {
        let ws = try FixtureWorkspace(name: "t2-f08-dot")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Dot")
        try ws.writeText("Dot/App.swift", content: "app")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: root.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let withDot = await engine.search(SearchQuery(rawText: "app", extensionFilters: [".swift"]))
        let withoutDot = await engine.search(SearchQuery(rawText: "app", extensionFilters: ["swift"]))
        XCTAssertEqual(withDot.map(\.entry.name), ["App.swift"])
        XCTAssertEqual(withDot.map(\.entry.path), withoutDot.map(\.entry.path))
    }

    func testUppercaseExtensionOnDiskMatchesLowercaseFilter() async throws {
        let ws = try FixtureWorkspace(name: "t2-f08-upper")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Upper")
        let pdfData = try ProgrammaticPDFBuilder.buildPDF(pages: ["Upper PDF"])
        try ws.writeData("Upper/REPORT.PDF", data: pdfData)
        try ws.writeText("Upper/NOTES.MD", content: "# Notes")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: root.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let pdfHits = await engine.search(SearchQuery(rawText: "report", extensionFilters: ["pdf"]))
        let mdHits = await engine.search(SearchQuery(rawText: "notes", extensionFilters: ["MD"]))
        XCTAssertEqual(pdfHits.map(\.entry.name), ["REPORT.PDF"])
        XCTAssertEqual(mdHits.map(\.entry.name), ["NOTES.MD"])
    }

    func testMultiDotFilenameMatchesFinalExtensionOnly() async throws {
        let ws = try FixtureWorkspace(name: "t2-f08-multidot")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Multi")
        try ws.writeData("Multi/archive.tar.gz", data: Data([0x1F, 0x8B]))

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: root.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let gzHits = await engine.search(SearchQuery(rawText: "archive", extensionFilters: ["gz"]))
        let tarHits = await engine.search(SearchQuery(rawText: "archive", extensionFilters: ["tar"]))
        XCTAssertEqual(gzHits.map(\.entry.name), ["archive.tar.gz"])
        XCTAssertTrue(tarHits.isEmpty)
    }

    func testExtensionlessFilesExcludedWhenFilterActive() async throws {
        let ws = try FixtureWorkspace(name: "t2-f08-noext")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("NoExt")
        try ws.writeText("NoExt/Makefile", content: "all:")
        try ws.writeText("NoExt/LICENSE", content: "MIT")
        try ws.writeText("NoExt/main.c", content: "int main(){return 0;}")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: root.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let filtered = await engine.search(SearchQuery(rawText: "", extensionFilters: ["c"]))
        XCTAssertEqual(filtered.map(\.entry.name), ["main.c"])

        let unfiltered = await engine.search(SearchQuery(rawText: "Makefile", extensionFilters: []))
        XCTAssertEqual(unfiltered.map(\.entry.name), ["Makefile"])
    }

    func testNonExistentExtensionReturnsZeroResults() async throws {
        let ws = try FixtureWorkspace(name: "t2-f08-none")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("None")
        try ws.writeText("None/file.txt", content: "hello")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: root.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "file", extensionFilters: ["no_such_ext_999"]))
        XCTAssertTrue(hits.isEmpty)
    }
}
