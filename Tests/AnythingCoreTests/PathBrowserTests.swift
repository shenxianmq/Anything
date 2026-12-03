import Darwin
import Foundation
import Testing
@testable import AnythingCore

@Suite("PathBrowser Tests")
struct PathBrowserTests {
    private func makeTempDir(_ prefix: String = "PathBrowserTests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("isPathQuery recognizes slash, tilde, and quoted paths without false positives on relative paths")
    func isPathQueryClassification() {
        #expect(PathBrowser.isPathQuery("/"))
        #expect(PathBrowser.isPathQuery("  /Applications  "))
        #expect(PathBrowser.isPathQuery("~"))
        #expect(PathBrowser.isPathQuery("~/"))
        #expect(PathBrowser.isPathQuery("~/.config"))
        #expect(PathBrowser.isPathQuery("~nobody/Documents"))
        #expect(PathBrowser.isPathQuery("\"/Users/test/My Folder\""))
        #expect(PathBrowser.isPathQuery("'~/My Folder/file.txt'"))

        #expect(!PathBrowser.isPathQuery(""))
        #expect(!PathBrowser.isPathQuery("   "))
        #expect(!PathBrowser.isPathQuery("network/api"))
        #expect(!PathBrowser.isPathQuery("src/AnythingCore"))
        #expect(!PathBrowser.isPathQuery("ext:swift"))
        #expect(!PathBrowser.isPathQuery("xmzb"))
    }

    @Test("Root and tilde paths resolve and list direct children")
    func rootAndTildeListing() {
        let rootResponse = PathBrowser.browse(query: SearchQuery(rawText: "/"))
        #expect(rootResponse.directoryExists)
        #expect(rootResponse.targetDirectory == "/")
        #expect(rootResponse.filterTerm.isEmpty)
        #expect(!rootResponse.results.isEmpty)

        let homeStd = URL(fileURLWithPath: NSHomeDirectory()).standardized.path
        let tildeResponse = PathBrowser.browse(query: SearchQuery(rawText: "~"))
        #expect(tildeResponse.directoryExists)
        #expect(tildeResponse.targetDirectory == homeStd)
        #expect(tildeResponse.filterTerm.isEmpty)

        let tildeSlashResponse = PathBrowser.browse(query: SearchQuery(rawText: "~/"))
        #expect(tildeSlashResponse.directoryExists)
        #expect(tildeSlashResponse.targetDirectory == homeStd)
        #expect(tildeSlashResponse.filterTerm.isEmpty)
    }

    @Test("Directory without trailing slash lists its contents directly, including hidden directories")
    func directoryWithoutTrailingSlashListsContents() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let hiddenDir = tempDir.appendingPathComponent(".config", isDirectory: true)
        try FileManager.default.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        try "{}".write(to: hiddenDir.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)
        let subDir = hiddenDir.appendingPathComponent("subapp", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try "nested".write(to: subDir.appendingPathComponent("ignored.txt"), atomically: true, encoding: .utf8)
        try "secret".write(to: hiddenDir.appendingPathComponent(".env"), atomically: true, encoding: .utf8)

        // Without trailing slash: should list .config contents directly, and NOT mark non-dot children as hidden!
        let responseNoSlash = PathBrowser.browse(query: SearchQuery(rawText: hiddenDir.path, includeHidden: false))
        #expect(responseNoSlash.directoryExists)
        #expect(responseNoSlash.targetDirectory == hiddenDir.standardized.path)
        #expect(responseNoSlash.filterTerm.isEmpty)
        #expect(responseNoSlash.totalVisibleEntries == 2)
        #expect(Set(responseNoSlash.results.map(\.entry.name)) == ["subapp", "settings.json"])
        #expect(responseNoSlash.results.allSatisfy { !$0.entry.isHidden })

        // With trailing slash + includeHidden: true -> includes .env, still non-recursive (no ignored.txt)
        let responseWithSlash = PathBrowser.browse(query: SearchQuery(rawText: hiddenDir.path + "/", includeHidden: true))
        #expect(responseWithSlash.directoryExists)
        #expect(responseWithSlash.totalVisibleEntries == 3)
        #expect(Set(responseWithSlash.results.map(\.entry.name)) == [".env", "subapp", "settings.json"])

        // Filtering inside .config with "con" must not match ancestor directory name
        let ancestorMismatch = PathBrowser.browse(query: SearchQuery(rawText: hiddenDir.path + "/con", includeHidden: false))
        #expect(ancestorMismatch.directoryExists)
        #expect(ancestorMismatch.results.isEmpty)
    }

    @Test("Trailing dot (~/. or /path/.) is not collapsed and matches hidden entries")
    func trailingDotPreservesDotFilter() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try FileManager.default.createDirectory(at: tempDir.appendingPathComponent(".config"), withIntermediateDirectories: true)
        try "v".write(to: tempDir.appendingPathComponent("visible.txt"), atomically: true, encoding: .utf8)

        let dotResponse = PathBrowser.browse(query: SearchQuery(rawText: tempDir.path + "/.", includeHidden: false))
        #expect(dotResponse.directoryExists)
        #expect(dotResponse.targetDirectory == tempDir.standardized.path)
        #expect(dotResponse.filterTerm == ".")
        #expect(dotResponse.results.map(\.entry.name) == [".config"])

        let tildeDot = PathBrowser.browse(query: SearchQuery(rawText: "~/.", includeHidden: false))
        #expect(tildeDot.directoryExists)
        #expect(tildeDot.targetDirectory == URL(fileURLWithPath: NSHomeDirectory()).standardized.path)
        #expect(tildeDot.filterTerm == ".")
    }

    @Test("Partial prefix and pinyin filtering work in path browse mode")
    func prefixAndPinyinFiltering() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let hiddenDir = tempDir.appendingPathComponent(".config", isDirectory: true)
        try FileManager.default.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        try "a".write(to: tempDir.appendingPathComponent("项目周报.md"), atomically: true, encoding: .utf8)
        try "b".write(to: tempDir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)

        // Dot prefix matches hidden dir even when includeHidden == false
        let dotPrefixResponse = PathBrowser.browse(query: SearchQuery(rawText: tempDir.path + "/.con", includeHidden: false))
        #expect(dotPrefixResponse.directoryExists)
        #expect(dotPrefixResponse.filterTerm == ".con")
        #expect(dotPrefixResponse.results.map(\.entry.name) == [".config"])

        // Pinyin initials match
        let pinyinResponse = PathBrowser.browse(query: SearchQuery(rawText: tempDir.path + "/xmzb", includeHidden: false))
        #expect(pinyinResponse.directoryExists)
        #expect(pinyinResponse.filterTerm == "xmzb")
        #expect(pinyinResponse.totalVisibleEntries == 2)
        #expect(pinyinResponse.results.map(\.entry.name) == ["项目周报.md"])
        #expect(pinyinResponse.results.first?.matchKind == .pinyinInitials)
    }

    @Test("UF_HIDDEN items are hidden when unfiltered but matchable when typing a filter term")
    func ufHiddenRules() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let libDir = tempDir.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: libDir, withIntermediateDirectories: true)
        try "normal".write(to: tempDir.appendingPathComponent("Desktop.txt"), atomically: true, encoding: .utf8)
        try "dot".write(to: tempDir.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)

        // Set UF_HIDDEN on Library
        var st = stat()
        #expect(lstat(libDir.path, &st) == 0)
        #expect(chflags(libDir.path, st.st_flags | UInt32(UF_HIDDEN)) == 0)

        // Unfiltered with includeHidden == false: skips both .zshrc and UF_HIDDEN Library
        let unfiltered = PathBrowser.browse(query: SearchQuery(rawText: tempDir.path + "/", includeHidden: false))
        #expect(unfiltered.results.map(\.entry.name) == ["Desktop.txt"])

        // Filtered with non-dot term "Lib": allows UF_HIDDEN Library, still skips .zshrc
        let filteredLib = PathBrowser.browse(query: SearchQuery(rawText: tempDir.path + "/Lib", includeHidden: false))
        #expect(filteredLib.results.map(\.entry.name) == ["Library"])

        let filteredZsh = PathBrowser.browse(query: SearchQuery(rawText: tempDir.path + "/zsh", includeHidden: false))
        #expect(filteredZsh.results.isEmpty)
    }

    @Test("Directory symlinks and broken symlinks are handled properly")
    func symlinkHandling() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let realSubdir = tempDir.appendingPathComponent("real_dir", isDirectory: true)
        try FileManager.default.createDirectory(at: realSubdir, withIntermediateDirectories: true)
        try "inside".write(to: realSubdir.appendingPathComponent("inside.txt"), atomically: true, encoding: .utf8)

        let dirSymlink = tempDir.appendingPathComponent("link_dir")
        try FileManager.default.createSymbolicLink(at: dirSymlink, withDestinationURL: realSubdir)

        let brokenSymlink = tempDir.appendingPathComponent("broken_link")
        try FileManager.default.createSymbolicLink(atPath: brokenSymlink.path, withDestinationPath: tempDir.appendingPathComponent("missing").path)

        let parentResponse = PathBrowser.browse(query: SearchQuery(rawText: tempDir.path + "/"))
        let linkEntry = parentResponse.results.first { $0.entry.name == "link_dir" }?.entry
        let brokenEntry = parentResponse.results.first { $0.entry.name == "broken_link" }?.entry
        #expect(linkEntry?.isDirectory == true)
        #expect(brokenEntry?.isDirectory == false)

        // Browsing the symlink without trailing slash lists real_dir contents
        let symlinkBrowse = PathBrowser.browse(query: SearchQuery(rawText: dirSymlink.path))
        #expect(symlinkBrowse.directoryExists)
        #expect(symlinkBrowse.results.map(\.entry.name) == ["inside.txt"])
    }

    @Test("KindFilter, extensionFilters, sortMode, foldersOnTop, and spaces work")
    func filtersSortingAndSpaces() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let spacedDir = tempDir.appendingPathComponent("My Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: spacedDir, withIntermediateDirectories: true)
        let subA = spacedDir.appendingPathComponent("alpha_dir", isDirectory: true)
        try FileManager.default.createDirectory(at: subA, withIntermediateDirectories: true)
        let smallFile = spacedDir.appendingPathComponent("a_small.md")
        let bigFile = spacedDir.appendingPathComponent("b_big.swift")
        try "1".write(to: smallFile, atomically: true, encoding: .utf8)
        try String(repeating: "x", count: 200).write(to: bigFile, atomically: true, encoding: .utf8)

        // Escaped space fallback
        let escapedQuery = tempDir.path + "/My\\ Folder/"
        let allResp = PathBrowser.browse(query: SearchQuery(rawText: escapedQuery, foldersOnTop: true))
        #expect(allResp.directoryExists)
        #expect(allResp.results.map(\.entry.name) == ["alpha_dir", "a_small.md", "b_big.swift"])

        // Kind filter: folders only
        let foldersOnly = PathBrowser.browse(query: SearchQuery(rawText: spacedDir.path, kindFilter: .folders))
        #expect(foldersOnly.results.map(\.entry.name) == ["alpha_dir"])

        // Extension filter: swift only
        let swiftOnly = PathBrowser.browse(query: SearchQuery(rawText: spacedDir.path, extensionFilters: ["swift"]))
        #expect(swiftOnly.results.map(\.entry.name) == ["b_big.swift"])

        // File size sort without foldersOnTop puts files first by size descending
        let sizeSorted = PathBrowser.browse(query: SearchQuery(rawText: spacedDir.path, sortMode: .fileSize, foldersOnTop: false))
        #expect(sizeSorted.results.map(\.entry.name) == ["b_big.swift", "a_small.md", "alpha_dir"])
    }

    @Test("Non-existent paths and unresolvable tilde users report directoryExists == false")
    func nonExistentPaths() {
        let badDir = PathBrowser.browse(query: SearchQuery(rawText: "/nonexistent_root_dir_\(UUID().uuidString)/foo"))
        #expect(!badDir.directoryExists)
        #expect(badDir.results.isEmpty)

        let badUser = PathBrowser.browse(query: SearchQuery(rawText: "~no_such_user_xyz_\(UUID().uuidString)/foo"))
        #expect(!badUser.directoryExists)
        #expect(badUser.results.isEmpty)
    }

    @Test("completionText preserves tilde prefix and appends trailing slash for directories")
    func completionTextFormatting() {
        let homeStd = URL(fileURLWithPath: NSHomeDirectory()).standardized.path
        let dirEntry = FileEntry(
            path: homeStd + "/.config/subapp",
            name: "subapp",
            isDirectory: true
        )
        let fileEntry = FileEntry(
            path: homeStd + "/.config/config.json",
            name: "config.json",
            isDirectory: false
        )
        let rootEntry = FileEntry(path: "/", name: "/", isDirectory: true)

        #expect(PathBrowser.completionText(for: dirEntry, originalQuery: "~/.config/sub") == "~/.config/subapp/")
        #expect(PathBrowser.completionText(for: fileEntry, originalQuery: "~/.config/con") == "~/.config/config.json")
        #expect(PathBrowser.completionText(for: dirEntry, originalQuery: homeStd + "/.config/sub") == homeStd + "/.config/subapp/")
        #expect(PathBrowser.completionText(for: rootEntry, originalQuery: "/") == "/")
    }

    @Test("FileIndexEngine.search handles path queries even with zero indexed folders")
    func fileIndexEngineSearchHandlesPathQueries() async throws {
        let tempDir = try makeTempDir("PathEngineTests")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try "hello".write(to: tempDir.appendingPathComponent("hello.swift"), atomically: true, encoding: .utf8)

        let engine = FileIndexEngine(
            snapshotURL: tempDir.appendingPathComponent("snapshot.json"),
            frecencyStore: nil
        )
        let results = await engine.search(SearchQuery(rawText: tempDir.path + "/hel"))
        #expect(results.map(\.entry.name) == ["hello.swift"])
    }
}
