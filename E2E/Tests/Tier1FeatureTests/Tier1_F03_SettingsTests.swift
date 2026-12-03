import AnythingCore
import E2ETestSupport
import Foundation
import XCTest

final class Tier1_F03_SettingsTests: XCTestCase {
    func testSearchConfigDefaultStartsEmpty() {
        let config = SearchConfig.default
        XCTAssertTrue(config.indexedFolders.isEmpty, "Initial indexedFolders must be empty")
        XCTAssertFalse(config.showHiddenFiles, "Hidden files must be hidden by default")
        XCTAssertTrue(config.exclusions.excludedFolders.isEmpty)
        XCTAssertEqual(config.themeMode, .system)
    }

    func testFreshJSONSettingsStoreLoadsZeroFolders() throws {
        let ws = try FixtureWorkspace(name: "f03-fresh")
        defer { ws.cleanup() }

        let settingsURL = ws.fileURL("nonexistent/settings.json")
        let store = JSONSettingsStore(fileURL: settingsURL)
        let loaded = try store.load()
        XCTAssertTrue(loaded.indexedFolders.isEmpty)
        XCTAssertFalse(loaded.showHiddenFiles)
    }

    func testAddAndPersistIndexedFoldersAcrossReload() throws {
        let ws = try FixtureWorkspace(name: "f03-add")
        defer { ws.cleanup() }

        let settingsURL = ws.fileURL("settings.json")
        let folderA = IndexedFolder(path: ws.fileURL("Work").path, displayName: "Work")
        let folderB = IndexedFolder(path: ws.fileURL("Docs").path, displayName: "Docs")

        var config = SearchConfig.default
        config.indexedFolders = [folderA, folderB]
        try JSONSettingsStore(fileURL: settingsURL).save(config)

        let reloaded = try JSONSettingsStore(fileURL: settingsURL).load()
        XCTAssertEqual(reloaded.indexedFolders.count, 2)
        XCTAssertEqual(reloaded.indexedFolders.map(\.id), [folderA.id, folderB.id])
        XCTAssertEqual(reloaded.indexedFolders.map(\.path), [folderA.path, folderB.path])
        XCTAssertEqual(reloaded.indexedFolders.map(\.displayName), ["Work", "Docs"])
    }

    func testRemoveIndexedFolderPersistsAcrossReload() throws {
        let ws = try FixtureWorkspace(name: "f03-remove")
        defer { ws.cleanup() }

        let settingsURL = ws.fileURL("settings.json")
        let folderA = IndexedFolder(path: ws.fileURL("A").path, displayName: "A")
        let folderB = IndexedFolder(path: ws.fileURL("B").path, displayName: "B")

        let store = JSONSettingsStore(fileURL: settingsURL)
        try store.save(SearchConfig(indexedFolders: [folderA, folderB]))

        var updated = try store.load()
        updated.indexedFolders.removeAll { $0.id == folderA.id }
        try store.save(updated)

        let reloaded = try JSONSettingsStore(fileURL: settingsURL).load()
        XCTAssertEqual(reloaded.indexedFolders.count, 1)
        XCTAssertEqual(reloaded.indexedFolders.first?.id, folderB.id)
    }

    func testSettingsStoreRespectsEnvVarOverride() throws {
        let ws = try FixtureWorkspace(name: "f03-env")
        defer { ws.cleanup() }

        let envSettingsURL = ws.fileURL("env_override/settings.json")
        let previous = ProcessInfo.processInfo.environment[JSONSettingsStore.environmentPathKey]
        setenv(JSONSettingsStore.environmentPathKey, envSettingsURL.path, 1)
        defer {
            if let previous {
                setenv(JSONSettingsStore.environmentPathKey, previous, 1)
            } else {
                unsetenv(JSONSettingsStore.environmentPathKey)
            }
        }

        let store = JSONSettingsStore(fileURL: nil)
        XCTAssertEqual(store.fileURL.standardizedFileURL.path, envSettingsURL.standardizedFileURL.path)

        let folder = IndexedFolder(path: ws.fileURL("Scoped").path, displayName: "Scoped")
        try store.save(SearchConfig(indexedFolders: [folder], showHiddenFiles: true))

        XCTAssertTrue(FileManager.default.fileExists(atPath: envSettingsURL.path))
        let reloaded = try JSONSettingsStore(fileURL: nil).load()
        XCTAssertEqual(reloaded.indexedFolders.count, 1)
        XCTAssertTrue(reloaded.showHiddenFiles)
    }
}
