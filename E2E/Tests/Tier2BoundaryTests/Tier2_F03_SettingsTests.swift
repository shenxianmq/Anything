import AnythingCore
import E2ETestSupport
import Foundation
import XCTest

final class Tier2_F03_SettingsTests: XCTestCase {
    func testCorruptJSONThrowsErrorWithoutCrash() throws {
        let ws = try FixtureWorkspace(name: "t2-f03-corrupt")
        defer { ws.cleanup() }

        let url = try ws.writeText("settings.json", content: "{corrupt json")
        let store = JSONSettingsStore(fileURL: url)
        XCTAssertThrowsError(try store.load())
    }

    func testEmptyFileThrowsErrorCleanly() throws {
        let ws = try FixtureWorkspace(name: "t2-f03-empty")
        defer { ws.cleanup() }

        let url = try ws.writeData("settings.json", data: Data())
        let store = JSONSettingsStore(fileURL: url)
        XCTAssertThrowsError(try store.load())
    }

    func testSaveCreatesMissingNestedParentDirectories() throws {
        let ws = try FixtureWorkspace(name: "t2-f03-nested")
        defer { ws.cleanup() }

        let nestedURL = ws.fileURL("nested/deep/dir/settings.json")
        let store = JSONSettingsStore(fileURL: nestedURL)
        try store.save(SearchConfig(showHiddenFiles: true, themeMode: .dark))

        XCTAssertTrue(FileManager.default.fileExists(atPath: nestedURL.path))
        let loaded = try store.load()
        XCTAssertTrue(loaded.showHiddenFiles)
        XCTAssertEqual(loaded.themeMode, .dark)
    }

    func testAtomicOverwriteLeavesNoTempFiles() throws {
        let ws = try FixtureWorkspace(name: "t2-f03-atomic")
        defer { ws.cleanup() }

        let parentDir = try ws.makeDirectory("Atomic")
        let url = parentDir.appendingPathComponent("settings.json")
        let store = JSONSettingsStore(fileURL: url)

        for i in 1...5 {
            let folder = IndexedFolder(path: ws.fileURL("F\(i)").path, displayName: "Folder\(i)")
            try store.save(SearchConfig(indexedFolders: [folder]))
        }

        let files = try FileManager.default.contentsOfDirectory(atPath: parentDir.path)
        XCTAssertEqual(files, ["settings.json"])
        let loaded = try store.load()
        XCTAssertEqual(loaded.indexedFolders.first?.displayName, "Folder5")
    }

    func testEmptyEnvVarFallsBackSafelyWithoutCrashing() throws {
        let ws = try FixtureWorkspace(name: "t2-f03-emptyenv")
        defer { ws.cleanup() }

        let previous = ProcessInfo.processInfo.environment[JSONSettingsStore.environmentPathKey]
        setenv(JSONSettingsStore.environmentPathKey, "", 1)
        defer {
            if let previous {
                setenv(JSONSettingsStore.environmentPathKey, previous, 1)
            } else {
                unsetenv(JSONSettingsStore.environmentPathKey)
            }
        }

        let explicitURL = ws.fileURL("explicit/settings.json")
        let store = JSONSettingsStore(fileURL: explicitURL)
        try store.save(SearchConfig(showHiddenFiles: true))
        XCTAssertTrue(try store.load().showHiddenFiles)
    }
}
