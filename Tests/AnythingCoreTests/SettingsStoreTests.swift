import Foundation
import XCTest
@testable import AnythingCore

final class SettingsStoreTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AnythingCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory, FileManager.default.fileExists(atPath: tempDirectory.path) {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        try super.tearDownWithError()
    }

    func testFirstLaunchStartsWithEmptyIndexedFoldersAndHiddenFilesDisabled() throws {
        let settingsURL = tempDirectory.appendingPathComponent("settings.json")
        let store = JSONSettingsStore(fileURL: settingsURL)

        let loaded = try store.load()
        XCTAssertEqual(loaded, SearchConfig.default)
        XCTAssertTrue(loaded.indexedFolders.isEmpty)
        XCTAssertFalse(loaded.showHiddenFiles)
        XCTAssertEqual(loaded.themeMode, .system)
        XCTAssertEqual(loaded.hotKey, HotKeySpec(keyCode: 49, modifiers: 2048))
        XCTAssertFalse(loaded.launchAtLogin)
        XCTAssertEqual(loaded.layoutMode, .singleColumn)
        XCTAssertEqual(loaded.themeAccent, .gray)
        XCTAssertEqual(loaded.quickExtensions, SearchConfig.defaultQuickExtensions)
        XCTAssertFalse(FileManager.default.fileExists(atPath: settingsURL.path))
    }

    func testAddAndRemoveFolderPersistenceRoundTrip() throws {
        let settingsURL = tempDirectory.appendingPathComponent("settings.json")
        let writerStore = JSONSettingsStore(fileURL: settingsURL)

        let localFolder = IndexedFolder(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            path: "/Users/demo/Projects/",
            displayName: "Projects",
            addedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let cloudFolder = IndexedFolder(
            id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            path: "/Users/demo/Library/CloudStorage/iCloudDrive",
            addedAt: Date(timeIntervalSince1970: 1_700_000_123)
        )

        var config = SearchConfig(
            indexedFolders: [localFolder, cloudFolder],
            exclusions: ExclusionRules(
                excludedFolders: ["node_modules", ".git"],
                excludedFilenames: [".DS_Store"],
                excludedKeywords: ["secret-draft"]
            ),
            showHiddenFiles: true,
            themeMode: .dark,
            hotKey: HotKeySpec(keyCode: 3, modifiers: 768),
            launchAtLogin: true
        )
        try writerStore.save(config)

        let readerStore = JSONSettingsStore(fileURL: settingsURL)
        let reloaded = try readerStore.load()
        XCTAssertEqual(reloaded, config)
        XCTAssertEqual(reloaded.indexedFolders.map(\.path), [
            "/Users/demo/Projects",
            "/Users/demo/Library/CloudStorage/iCloudDrive"
        ])
        XCTAssertEqual(reloaded.indexedFolders[1].displayName, "iCloudDrive")

        config.indexedFolders.removeFirst()
        config.showHiddenFiles = false
        try writerStore.save(config)

        let secondReaderStore = JSONSettingsStore(fileURL: settingsURL)
        let afterRemoval = try secondReaderStore.load()
        XCTAssertEqual(afterRemoval.indexedFolders, [cloudFolder])
        XCTAssertFalse(afterRemoval.showHiddenFiles)
    }

    func testSaveCreatesMissingParentDirectoriesAndWritesAtomically() throws {
        let nestedURL = tempDirectory
            .appendingPathComponent("nested", isDirectory: true)
            .appendingPathComponent("sub", isDirectory: true)
            .appendingPathComponent("settings.json")
        let store = JSONSettingsStore(fileURL: nestedURL)

        let config = SearchConfig(
            indexedFolders: [IndexedFolder(path: "/Users/demo/Documents", addedAt: Date(timeIntervalSince1970: 1_700_000_000))],
            showHiddenFiles: false,
            themeMode: .light
        )
        try store.save(config)

        XCTAssertTrue(FileManager.default.fileExists(atPath: nestedURL.path))
        let rawText = try String(contentsOf: nestedURL, encoding: .utf8)
        XCTAssertTrue(rawText.contains("\"showHiddenFiles\" : false"))

        let parentContents = try FileManager.default.contentsOfDirectory(atPath: nestedURL.deletingLastPathComponent().path)
        XCTAssertEqual(parentContents, ["settings.json"])
    }

    func testCorruptSettingsFileThrowsDecodingError() throws {
        let settingsURL = tempDirectory.appendingPathComponent("corrupt.json")
        try Data("{not valid json".utf8).write(to: settingsURL)

        let store = JSONSettingsStore(fileURL: settingsURL)
        XCTAssertThrowsError(try store.load())
    }

    func testBackwardCompatiblePartialJSONDecoding() throws {
        let settingsURL = tempDirectory.appendingPathComponent("partial.json")
        let partialJSON = """
        {
          "indexedFolders": [
            {
              "path": "/Users/demo/Notes/"
            }
          ]
        }
        """
        try Data(partialJSON.utf8).write(to: settingsURL)

        let store = JSONSettingsStore(fileURL: settingsURL)
        let decoded = try store.load()

        XCTAssertEqual(decoded.indexedFolders.count, 1)
        XCTAssertEqual(decoded.indexedFolders[0].path, "/Users/demo/Notes")
        XCTAssertEqual(decoded.indexedFolders[0].displayName, "Notes")
        XCTAssertEqual(decoded.exclusions, ExclusionRules())
        XCTAssertFalse(decoded.showHiddenFiles)
        XCTAssertEqual(decoded.themeMode, .system)
        XCTAssertEqual(decoded.hotKey, .defaultOptionSpace)
        XCTAssertFalse(decoded.launchAtLogin)
        XCTAssertEqual(decoded.entryKindFilter, .all)
        XCTAssertTrue(decoded.rememberLastQuery)
        XCTAssertEqual(decoded.lastQuery, "")
        XCTAssertEqual(decoded.layoutMode, .singleColumn)
        XCTAssertEqual(decoded.themeAccent, .gray)
        XCTAssertEqual(decoded.quickExtensions, SearchConfig.defaultQuickExtensions)
    }

    func testQuickExtensionsNormalizationEmptyArrayAndPersistenceRoundTrip() throws {
        XCTAssertEqual(
            SearchConfig.normalizeQuickExtensionInput(" .Swift, md，JSON   ..py\n.swift ,  "),
            ["swift", "md", "json", "py"]
        )
        XCTAssertEqual(
            SearchConfig.normalizeQuickExtensions([" .TS ", "ts", "", "...", "YML"]),
            ["ts", "yml"]
        )

        let settingsURL = tempDirectory.appendingPathComponent("quick-extensions.json")
        let store = JSONSettingsStore(fileURL: settingsURL)

        let custom = SearchConfig(quickExtensions: [".TS", "py", "ts", "  "])
        XCTAssertEqual(custom.quickExtensions, ["ts", "py"])
        try store.save(custom)

        let reloadedCustom = try JSONSettingsStore(fileURL: settingsURL).load()
        XCTAssertEqual(reloadedCustom.quickExtensions, ["ts", "py"])

        // Explicit empty array must persist as empty instead of falling back to defaults
        let cleared = SearchConfig(quickExtensions: [])
        try store.save(cleared)
        let reloadedEmpty = try JSONSettingsStore(fileURL: settingsURL).load()
        XCTAssertEqual(reloadedEmpty.quickExtensions, [])

        // Decoding unnormalized JSON normalizes in order
        let rawURL = tempDirectory.appendingPathComponent("unnormalized-quick-ext.json")
        let rawJSON = """
        {
          "quickExtensions": [".RS", " go ", "rs", "", ".."]
        }
        """
        try Data(rawJSON.utf8).write(to: rawURL)
        let decodedRaw = try JSONSettingsStore(fileURL: rawURL).load()
        XCTAssertEqual(decodedRaw.quickExtensions, ["rs", "go"])
    }

    func testLayoutModeAndThemeAccentPersistenceRoundTrip() throws {
        let settingsURL = tempDirectory.appendingPathComponent("layout-and-accent.json")
        let store = JSONSettingsStore(fileURL: settingsURL)

        let defaults = try store.load()
        XCTAssertEqual(defaults.layoutMode, .singleColumn)
        XCTAssertEqual(defaults.themeAccent, .gray)
        XCTAssertEqual(PanelLayoutMode.singleColumn.displayTitle, "单栏")
        XCTAssertEqual(PanelLayoutMode.dualColumn.displayTitle, "双栏")
        XCTAssertEqual(ThemeAccent.purple.displayTitle, "紫色")
        XCTAssertEqual(ThemeAccent.blue.displayTitle, "蓝色")
        XCTAssertEqual(ThemeAccent.gray.displayTitle, "灰色")

        var custom = SearchConfig(
            themeMode: .dark,
            layoutMode: .dualColumn,
            themeAccent: .blue
        )
        try store.save(custom)

        let reloadedBlue = try JSONSettingsStore(fileURL: settingsURL).load()
        XCTAssertEqual(reloadedBlue.layoutMode, .dualColumn)
        XCTAssertEqual(reloadedBlue.themeAccent, .blue)

        custom.layoutMode = .singleColumn
        custom.themeAccent = .gray
        try store.save(custom)

        let reloadedGray = try JSONSettingsStore(fileURL: settingsURL).load()
        XCTAssertEqual(reloadedGray.layoutMode, .singleColumn)
        XCTAssertEqual(reloadedGray.themeAccent, .gray)
    }

    func testEntryKindFilterAndRememberLastQueryPersistenceRoundTrip() throws {
        let settingsURL = tempDirectory.appendingPathComponent("kind-and-query.json")
        let store = JSONSettingsStore(fileURL: settingsURL)

        let defaults = try store.load()
        XCTAssertEqual(defaults.entryKindFilter, .all)
        XCTAssertTrue(defaults.rememberLastQuery)
        XCTAssertEqual(defaults.lastQuery, "")

        let custom = SearchConfig(
            showHiddenFiles: true,
            entryKindFilter: .folders,
            rememberLastQuery: false,
            lastQuery: "项目方案"
        )
        try store.save(custom)

        let reloaded = try JSONSettingsStore(fileURL: settingsURL).load()
        XCTAssertEqual(reloaded.entryKindFilter, .folders)
        XCTAssertFalse(reloaded.rememberLastQuery)
        XCTAssertEqual(reloaded.lastQuery, "项目方案")
        XCTAssertTrue(reloaded.showHiddenFiles)

        var filesConfig = reloaded
        filesConfig.entryKindFilter = .files
        filesConfig.rememberLastQuery = true
        try store.save(filesConfig)

        let reloadedFiles = try JSONSettingsStore(fileURL: settingsURL).load()
        XCTAssertEqual(reloadedFiles.entryKindFilter, .files)
        XCTAssertTrue(reloadedFiles.rememberLastQuery)
    }

    func testEnvironmentVariableOverrideAndPrecedence() throws {
        let envKey = JSONSettingsStore.environmentPathKey
        let priorValue = ProcessInfo.processInfo.environment[envKey]
        defer {
            if let priorValue {
                setenv(envKey, priorValue, 1)
            } else {
                unsetenv(envKey)
            }
        }

        let envSettingsURL = tempDirectory.appendingPathComponent("env-override/settings.json")
        setenv(envKey, envSettingsURL.path, 1)

        let envStore = JSONSettingsStore(fileURL: nil)
        XCTAssertEqual(envStore.fileURL.standardizedFileURL, envSettingsURL.standardizedFileURL)

        let config = SearchConfig(
            indexedFolders: [IndexedFolder(path: "/Users/demo/Work", addedAt: Date(timeIntervalSince1970: 1_700_000_000))],
            showHiddenFiles: true
        )
        try envStore.save(config)
        XCTAssertEqual(try envStore.load(), config)

        let explicitURL = tempDirectory.appendingPathComponent("explicit/settings.json")
        let explicitStore = JSONSettingsStore(fileURL: explicitURL)
        XCTAssertEqual(explicitStore.fileURL.standardizedFileURL, explicitURL.standardizedFileURL)
        XCTAssertEqual(try explicitStore.load(), SearchConfig.default)

        setenv(envKey, "   ", 1)
        let fallbackFromWhitespace = JSONSettingsStore(fileURL: nil)
        XCTAssertTrue(fallbackFromWhitespace.fileURL.path.hasSuffix("/Anything/settings.json"))

        unsetenv(envKey)
        let fallbackUnset = JSONSettingsStore(fileURL: nil)
        XCTAssertTrue(fallbackUnset.fileURL.path.hasSuffix("/Anything/settings.json"))
    }

    func testSubsecondDateRoundTripPreservesExactEquatableEquality() throws {
        let settingsURL = tempDirectory.appendingPathComponent("subsecond.json")
        let writerStore = JSONSettingsStore(fileURL: settingsURL)

        let liveFolder = IndexedFolder(
            id: UUID(uuidString: "33333333-3333-3333-3333-333333333333")!,
            path: "/Users/demo/LiveNow"
        )
        let preciseFolder = IndexedFolder(
            id: UUID(uuidString: "44444444-4444-4444-4444-444444444444")!,
            path: "/Users/demo/Precise",
            addedAt: Date(timeIntervalSinceReferenceDate: 754_321_000.1234567)
        )
        let config = SearchConfig(
            indexedFolders: [liveFolder, preciseFolder],
            exclusions: ExclusionRules(excludedFolders: ["node_modules"]),
            showHiddenFiles: true,
            themeMode: .dark
        )

        try writerStore.save(config)
        let reloaded = try JSONSettingsStore(fileURL: settingsURL).load()

        XCTAssertEqual(reloaded, config)
        XCTAssertEqual(
            reloaded.indexedFolders[0].addedAt.timeIntervalSinceReferenceDate,
            liveFolder.addedAt.timeIntervalSinceReferenceDate
        )
        XCTAssertEqual(
            reloaded.indexedFolders[1].addedAt.timeIntervalSinceReferenceDate,
            754_321_000.1234567
        )
    }

    func testCoreModelContracts() {
        let entry = FileEntry(path: "/Users/demo/Notes/Readme.MD", name: "Readme.MD", size: 42, modifiedAt: 123.0)
        XCTAssertEqual(entry.id, "/Users/demo/Notes/Readme.MD")
        XCTAssertEqual(entry.nameLower, "readme.md")
        XCTAssertEqual(entry.extLower, "md")
        XCTAssertFalse(entry.isDataless)

        let dirEntry = FileEntry(path: "/Users/demo/Notes.v2/", name: "Notes.v2", isDirectory: true)
        XCTAssertEqual(dirEntry.id, "/Users/demo/Notes.v2")
        XCTAssertEqual(dirEntry.extLower, "")

        let query = SearchQuery(rawText: "readme", extensionFilters: ["md"], includeHidden: false, searchContent: true)
        XCTAssertEqual(query.maxResults, 100)

        let snippet = ContentMatchSnippet(lineNumber: 12, pageNumber: nil, snippet: "hello world")
        let result = SearchResult(entry: entry, score: 0.95, matchedSnippet: snippet.snippet, matchKind: .contentMatch, contentSnippet: snippet)
        XCTAssertEqual(result.id, entry.id)
        XCTAssertEqual(result.matchKind, .contentMatch)
        XCTAssertEqual(SupportedContentCategory.allCases, [.plainText, .sourceCode, .markdown, .json, .pdf])
    }

    func testSortModeAndFoldersOnTopPersistenceAndLegacyBackwardCompatibility() throws {
        XCTAssertEqual(SearchConfig.default.sortMode, .relevance)
        XCTAssertFalse(SearchConfig.default.foldersOnTop)

        let settingsURL = tempDirectory.appendingPathComponent("sort-settings.json")
        let store = JSONSettingsStore(fileURL: settingsURL)

        let customConfig = SearchConfig(
            sortMode: .fileSize,
            foldersOnTop: true
        )
        try store.save(customConfig)

        let reloaded = try JSONSettingsStore(fileURL: settingsURL).load()
        XCTAssertEqual(reloaded.sortMode, .fileSize)
        XCTAssertTrue(reloaded.foldersOnTop)

        let legacyURL = tempDirectory.appendingPathComponent("legacy-no-sort.json")
        let legacyJSON = """
        {
          "showHiddenFiles": true,
          "themeMode": "dark",
          "layoutMode": "dualColumn",
          "themeAccent": "blue"
        }
        """
        try Data(legacyJSON.utf8).write(to: legacyURL)

        let decodedLegacy = try JSONSettingsStore(fileURL: legacyURL).load()
        XCTAssertTrue(decodedLegacy.showHiddenFiles)
        XCTAssertEqual(decodedLegacy.themeMode, .dark)
        XCTAssertEqual(decodedLegacy.sortMode, .relevance)
        XCTAssertFalse(decodedLegacy.foldersOnTop)
    }
}
