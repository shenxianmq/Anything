import Foundation
import XCTest
@testable import AnythingCore

final class IndexSnapshotStoreTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AnythingSnapshotTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory, FileManager.default.fileExists(atPath: tempDirectory.path) {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        try super.tearDownWithError()
    }

    func testMissingSnapshotReturnsNil() throws {
        let store = IndexSnapshotStore(snapshotURL: tempDirectory.appendingPathComponent("missing.json"))
        XCTAssertNil(try store.load())
    }

    func testAtomicSaveAndLoadRoundTrip() throws {
        let nestedURL = tempDirectory
            .appendingPathComponent("nested", isDirectory: true)
            .appendingPathComponent("cache", isDirectory: true)
            .appendingPathComponent("index-snapshot.json")
        let store = IndexSnapshotStore(snapshotURL: nestedURL)

        let folder = IndexedFolder(
            id: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            path: "/Users/demo/Docs",
            displayName: "Docs",
            addedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let exclusions = ExclusionRules(
            excludedFolders: ["node_modules"],
            excludedFilenames: ["*.tmp"],
            excludedKeywords: ["secret"]
        )
        let entry1 = FileEntry(
            path: "/Users/demo/Docs/项目需求文档_v2.md",
            name: "项目需求文档_v2.md",
            pinyinInitials: "xmxqwdv2m",
            pinyinFull: "xiangmuxuqiuwendangv2md",
            isDirectory: false,
            isHidden: false,
            size: 2048,
            modifiedAt: 1_700_000_100,
            isDataless: false
        )
        let entry2 = FileEntry(
            path: "/Users/demo/Docs/.hidden_cloud.pdf",
            name: ".hidden_cloud.pdf",
            pinyinInitials: "hcp",
            pinyinFull: "hiddencloudpdf",
            isDirectory: false,
            isHidden: true,
            size: 0,
            modifiedAt: 1_700_000_200,
            isDataless: true
        )

        let snapshot = IndexSnapshot(
            folders: [folder],
            exclusions: exclusions,
            entriesByFolder: [folder.path: [entry1, entry2]],
            savedAt: Date(timeIntervalSince1970: 1_700_000_300)
        )
        try store.save(snapshot)

        let dirContents = try FileManager.default.contentsOfDirectory(atPath: nestedURL.deletingLastPathComponent().path)
        XCTAssertEqual(dirContents, ["index-snapshot.json"])

        let reloaded = try store.load()
        XCTAssertEqual(reloaded, snapshot)
        XCTAssertEqual(reloaded?.entries, [entry1, entry2])
    }

    func testCorruptOrIncompatibleSnapshotHandling() throws {
        let corruptURL = tempDirectory.appendingPathComponent("corrupt.json")
        try Data("{broken".utf8).write(to: corruptURL)
        let corruptStore = IndexSnapshotStore(snapshotURL: corruptURL)
        XCTAssertThrowsError(try corruptStore.load())

        let oldSchemaURL = tempDirectory.appendingPathComponent("old-schema.json")
        let oldSnapshot = IndexSnapshot(schemaVersion: 999, entriesByFolder: [:])
        try IndexSnapshotStore(snapshotURL: oldSchemaURL).save(oldSnapshot)
        XCTAssertNil(try IndexSnapshotStore(snapshotURL: oldSchemaURL).load())
    }

    func testEnvironmentOverrideAndPrecedence() throws {
        let envKey = IndexSnapshotStore.environmentPathKey
        let prior = ProcessInfo.processInfo.environment[envKey]
        defer {
            if let prior {
                setenv(envKey, prior, 1)
            } else {
                unsetenv(envKey)
            }
        }

        let envURL = tempDirectory.appendingPathComponent("env/snapshot.json")
        setenv(envKey, envURL.path, 1)

        let envStore = IndexSnapshotStore(snapshotURL: nil)
        XCTAssertEqual(envStore.fileURL.standardizedFileURL, envURL.standardizedFileURL)

        let explicitURL = tempDirectory.appendingPathComponent("explicit/snapshot.json")
        let explicitStore = IndexSnapshotStore(snapshotURL: explicitURL)
        XCTAssertEqual(explicitStore.fileURL.standardizedFileURL, explicitURL.standardizedFileURL)

        setenv(envKey, "   ", 1)
        let whitespaceStore = IndexSnapshotStore(snapshotURL: nil)
        XCTAssertTrue(whitespaceStore.fileURL.path.hasSuffix("/Anything/index-snapshot.json"))
    }

    func testSubsecondDateRoundTripPreservesExactEquatableEquality() throws {
        let snapshotURL = tempDirectory.appendingPathComponent("subsecond-snapshot.json")
        let store = IndexSnapshotStore(snapshotURL: snapshotURL)

        let liveFolder = IndexedFolder(
            id: UUID(uuidString: "12121212-1212-1212-1212-121212121212")!,
            path: "/Users/demo/Live"
        )
        let preciseFolder = IndexedFolder(
            id: UUID(uuidString: "34343434-3434-3434-3434-343434343434")!,
            path: "/Users/demo/Precise",
            addedAt: Date(timeIntervalSinceReferenceDate: 754_321_000.1234567)
        )
        let snapshot = IndexSnapshot(
            folders: [liveFolder, preciseFolder],
            exclusions: ExclusionRules(excludedFolders: [".git"]),
            entriesByFolder: [:],
            savedAt: Date(timeIntervalSinceReferenceDate: 754_321_999.9876543)
        )

        try store.save(snapshot)
        let reloaded = try IndexSnapshotStore(snapshotURL: snapshotURL).load()

        XCTAssertEqual(reloaded, snapshot)
        XCTAssertEqual(reloaded?.savedAt.timeIntervalSinceReferenceDate, 754_321_999.9876543)
        XCTAssertEqual(
            reloaded?.folders.first?.addedAt.timeIntervalSinceReferenceDate,
            liveFolder.addedAt.timeIntervalSinceReferenceDate
        )
    }

    func testBinaryLZFSEFormatMagicCompressionAndCustomOverridesRoundTrip() throws {
        let snapshotURL = tempDirectory.appendingPathComponent("binary-roundtrip.json")
        let store = IndexSnapshotStore(snapshotURL: snapshotURL)

        let folderA = IndexedFolder(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
            path: "/Users/demo/Projects",
            displayName: "Projects",
            addedAt: Date(timeIntervalSinceReferenceDate: 754_000_000.987654)
        )

        var entries: [FileEntry] = []
        entries.reserveCapacity(1_505)

        // Custom override entry (different name/nameLower/extLower/relativePathLower and out-of-bucket path)
        let customOverride = FileEntry(
            path: "/OtherMount/External/CustomName.BIN",
            name: "AliasDisplayName",
            nameLower: "custom_override_lower",
            extLower: "customext",
            pinyinInitials: "cs",
            pinyinFull: "ceshi",
            isDirectory: false,
            isHidden: true,
            size: 987_654_321,
            modifiedAt: 1_712_345_678.54321,
            isDataless: true,
            relativePathLower: "custom/rel/path"
        )
        entries.append(customOverride)

        // Entry with nil relativePathLower and zero size/modifiedAt
        let zeroDir = FileEntry(
            path: "/Users/demo/Projects/EmptyDir",
            name: "EmptyDir",
            isDirectory: true,
            isHidden: false,
            size: 0,
            modifiedAt: 0,
            isDataless: false,
            relativePathLower: nil
        )
        entries.append(zeroDir)

        // Realistic corpus entries (ASCII + CJK with pinyin)
        for i in 0..<1_500 {
            let isCJK = (i % 5 == 0)
            let rel = isCJK
                ? "module_\(i % 20)/项目需求文档_\(i).md"
                : "module_\(i % 20)/src/ComponentService_\(i).swift"
            let name = URL(fileURLWithPath: rel).lastPathComponent
            entries.append(
                FileEntry(
                    path: "/Users/demo/Projects/\(rel)",
                    name: name,
                    pinyinInitials: isCJK ? "xmxqwd\(i)" : "",
                    pinyinFull: isCJK ? "xiangmuxuqiuwendang\(i)" : "",
                    isDirectory: false,
                    isHidden: i % 37 == 0,
                    size: UInt64(1024 + i * 17),
                    modifiedAt: 1_700_000_000.125 + Double(i),
                    isDataless: i % 41 == 0,
                    relativePathLower: StringNormalization.precomposedLower(rel)
                )
            )
        }

        let snapshot = IndexSnapshot(
            folders: [folderA],
            exclusions: ExclusionRules(
                excludedFolders: [".git", "node_modules"],
                excludedFilenames: ["*.tmp"],
                excludedKeywords: ["secret"]
            ),
            entriesByFolder: [folderA.path: entries],
            savedAt: Date(timeIntervalSinceReferenceDate: 754_111_222.333444)
        )

        let saveStart = DispatchTime.now().uptimeNanoseconds
        try store.save(snapshot)
        let saveMs = Double(DispatchTime.now().uptimeNanoseconds - saveStart) / 1_000_000.0

        let binaryData = try Data(contentsOf: snapshotURL)
        XCTAssertEqual(Array(binaryData.prefix(4)), Array("BFSB".utf8))

        let jsonEncoder = JSONEncoder()
        jsonEncoder.dateEncodingStrategy = .deferredToDate
        let legacyJSONData = try jsonEncoder.encode(snapshot)

        print(
            "[SnapshotBench] entries=\(entries.count) JSON=\(legacyJSONData.count)B " +
            "BFSB+LZFSE=\(binaryData.count)B ratio=\(String(format: "%.1fx", Double(legacyJSONData.count) / Double(max(1, binaryData.count)))) " +
            "save=\(String(format: "%.2f", saveMs))ms"
        )
        XCTAssertLessThan(binaryData.count * 5, legacyJSONData.count, "Binary LZFSE snapshot should be >5x smaller than JSON")

        let loadStart = DispatchTime.now().uptimeNanoseconds
        let reloaded = try store.load()
        let loadMs = Double(DispatchTime.now().uptimeNanoseconds - loadStart) / 1_000_000.0
        print("[SnapshotBench] load=\(String(format: "%.2f", loadMs))ms")

        XCTAssertEqual(reloaded, snapshot)
        XCTAssertEqual(reloaded?.entriesByFolder[folderA.path]?.first, customOverride)
        XCTAssertEqual(reloaded?.entriesByFolder[folderA.path]?[1], zeroDir)
    }

    func testLegacyJSONSnapshotBackwardCompatibilityAndCorruptBinaryThrows() throws {
        // Legacy JSON v2 snapshot still loads cleanly
        let legacyURL = tempDirectory.appendingPathComponent("legacy-v2.json")
        let folder = IndexedFolder(
            id: UUID(uuidString: "AAAAAAAA-1111-2222-3333-BBBBBBBBBBBB")!,
            path: "/Users/demo/Legacy",
            displayName: "Legacy",
            addedAt: Date(timeIntervalSinceReferenceDate: 750_000_000.5)
        )
        let entry = FileEntry(
            path: "/Users/demo/Legacy/README.md",
            name: "README.md",
            size: 128,
            modifiedAt: 1_700_000_000.25,
            relativePathLower: "readme.md"
        )
        let expected = IndexSnapshot(
            folders: [folder],
            exclusions: ExclusionRules(excludedFolders: ["build"]),
            entriesByFolder: [folder.path: [entry]],
            savedAt: Date(timeIntervalSinceReferenceDate: 750_000_100.75)
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .deferredToDate
        try encoder.encode(expected).write(to: legacyURL)

        let loadedLegacy = try IndexSnapshotStore(snapshotURL: legacyURL).load()
        XCTAssertEqual(loadedLegacy, expected)

        // Corrupt BFSB header (too short) throws
        let shortBinaryURL = tempDirectory.appendingPathComponent("short-binary.json")
        try Data("BFSB12".utf8).write(to: shortBinaryURL)
        XCTAssertThrowsError(try IndexSnapshotStore(snapshotURL: shortBinaryURL).load())

        // Corrupt BFSB LZFSE payload throws
        let corruptPayloadURL = tempDirectory.appendingPathComponent("corrupt-payload.json")
        var corruptPayload = Data("BFSB".utf8)
        var fmt: UInt32 = UInt32(1).littleEndian
        var schema: UInt32 = UInt32(IndexSnapshot.currentSchemaVersion).littleEndian
        withUnsafeBytes(of: &fmt) { corruptPayload.append(contentsOf: $0) }
        withUnsafeBytes(of: &schema) { corruptPayload.append(contentsOf: $0) }
        corruptPayload.append(contentsOf: [0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x02])
        try corruptPayload.write(to: corruptPayloadURL)
        XCTAssertThrowsError(try IndexSnapshotStore(snapshotURL: corruptPayloadURL).load())
    }
}
