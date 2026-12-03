import AnythingCore
import E2ETestSupport
import Foundation
import XCTest

final class Tier1_F08_ExtensionFilterTests: XCTestCase {
    func testSingleExtensionFilter() async throws {
        let ws = try FixtureWorkspace(name: "f08-single")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("Files")
        try ws.writeText("Files/a.swift", content: "swift")
        try ws.writeText("Files/a.md", content: "md")
        try ws.writeText("Files/a.json", content: "{}")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "a", extensionFilters: ["swift"]))
        XCTAssertEqual(hits.map(\.entry.name), ["a.swift"])
    }

    func testMultipleExtensionFilterUnion() async throws {
        let ws = try FixtureWorkspace(name: "f08-multi")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("Files")
        try ws.writeText("Files/a.swift", content: "swift")
        try ws.writeText("Files/a.md", content: "md")
        try ws.writeText("Files/a.json", content: "{}")
        try ws.writeText("Files/a.txt", content: "txt")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "a", extensionFilters: ["md", "json"]))
        XCTAssertEqual(Set(hits.map(\.entry.name)), ["a.md", "a.json"])
    }

    func testInlineExtSyntaxFiltering() async throws {
        let ws = try FixtureWorkspace(name: "f08-inline")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("Docs")
        let pdfData = try ProgrammaticPDFBuilder.buildPDF(pages: ["Spec PDF"])
        try ws.writeData("Docs/spec.pdf", data: pdfData)
        try ws.writeText("Docs/spec.md", content: "Spec MD")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "ext:pdf spec"))
        XCTAssertEqual(hits.map(\.entry.name), ["spec.pdf"])
    }

    func testExtensionFilterCombinedWithFilenameQuery() async throws {
        let ws = try FixtureWorkspace(name: "f08-combo")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("Cfg")
        try ws.writeText("Cfg/config.json", content: "{}")
        try ws.writeText("Cfg/data.json", content: "{}")
        try ws.writeText("Cfg/config.yaml", content: "key: val")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "config", extensionFilters: ["json"]))
        XCTAssertEqual(hits.map(\.entry.name), ["config.json"])
    }

    func testClearingExtensionFilterRestoresAllMatches() async throws {
        let ws = try FixtureWorkspace(name: "f08-clear")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("All")
        try ws.writeText("All/a.swift", content: "s")
        try ws.writeText("All/a.md", content: "m")
        try ws.writeText("All/a.json", content: "{}")
        try ws.writeText("All/a.txt", content: "t")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let filtered = await engine.search(SearchQuery(rawText: "a", extensionFilters: ["md"]))
        XCTAssertEqual(filtered.map(\.entry.name), ["a.md"])

        let restored = await engine.search(SearchQuery(rawText: "a", extensionFilters: []))
        XCTAssertEqual(Set(restored.map(\.entry.name)), ["a.swift", "a.md", "a.json", "a.txt"])
    }
}
