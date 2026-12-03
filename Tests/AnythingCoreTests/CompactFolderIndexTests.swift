import Foundation
import XCTest
@testable import AnythingCore

final class CompactFolderIndexTests: XCTestCase {
    private let scorer = SearchScorer()
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AnythingCompactTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory, FileManager.default.fileExists(atPath: tempDirectory.path) {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        try super.tearDownWithError()
    }

    // MARK: - 1. Struct Memory Layout Assertions

    func testStructMemoryLayouts() {
        XCTAssertLessThanOrEqual(MemoryLayout<CompactFolderIndex.CompactRecord>.stride, 40)
        XCTAssertLessThanOrEqual(MemoryLayout<CompactFolderIndex.DirSpan>.stride, 16)
        XCTAssertLessThanOrEqual(MemoryLayout<CompactFolderIndex.PinyinSpan>.stride, 16)
    }

    // MARK: - 2. Full-Dimension Differential Testing (Legacy vs Compact)

    func testDifferentialSearchParityAcrossAllDimensions() {
        let (legacyBuckets, compactBuckets, frecencyBonuses) = makeDifferentialCorpus()
        let totalEntries = legacyBuckets.reduce(0) { $0 + $1.count }
        XCTAssertGreaterThanOrEqual(totalEntries, 1_500)
        XCTAssertEqual(compactBuckets.reduce(0) { $0 + $1.liveCount }, totalEntries)

        // Verify custom overrides were actually routed to customOverrides while standard entries stayed compact
        XCTAssertEqual(compactBuckets[0].base.customOverrides.count, 0)
        XCTAssertEqual(compactBuckets[1].base.customOverrides.count, 0)
        XCTAssertGreaterThanOrEqual(compactBuckets[2].base.customOverrides.count, 5)

        let queries: [(label: String, query: SearchQuery)] = [
            // 1. Exact filename
            ("exact_ascii", SearchQuery(rawText: "alpha", maxResults: 100)),
            ("exact_readme", SearchQuery(rawText: "readme.md", maxResults: 100)),
            ("exact_dotdot", SearchQuery(rawText: "..foo", includeHidden: true, maxResults: 100)),
            ("exact_trailing_dot", SearchQuery(rawText: "foo.", maxResults: 100)),

            // 2. Prefix & stem prefix bonus
            ("prefix_mixed_case", SearchQuery(rawText: "Application", maxResults: 100)),
            ("stem_prefix_bonus", SearchQuery(rawText: "report", maxResults: 100)),
            ("multi_dot_ext_tar_gz", SearchQuery(rawText: "archive", extensionFilters: ["gz"], maxResults: 100)),

            // 3. Substring, boundary substring, NFD decomposed Unicode
            ("substring_boundary", SearchQuery(rawText: "manager", maxResults: 100)),
            ("nfd_accented_nfc_query", SearchQuery(rawText: "café", maxResults: 100)),
            ("nfd_accented_nfd_query", SearchQuery(rawText: "cafe\u{0301}", maxResults: 100)),
            ("nfd_hangul_query", SearchQuery(rawText: "한글", maxResults: 100)),

            // 4. Pinyin initials (exact / prefix / substring) & polyphonic Chinese
            ("pinyin_initials_exact", SearchQuery(rawText: "xmxqwd", maxResults: 100)),
            ("pinyin_initials_polyphonic", SearchQuery(rawText: "cqyh", maxResults: 100)),
            ("pinyin_initials_substring", SearchQuery(rawText: "sjgf", maxResults: 100)),

            // 5. Hybrid Chinese-English pinyin
            ("hybrid_head_en_pinyin", SearchQuery(rawText: "anythingsjgf", maxResults: 100)),
            ("hybrid_tail_pinyin_digits", SearchQuery(rawText: "xmxqwdv2", maxResults: 100)),
            ("hybrid_tail_pinyin_ext", SearchQuery(rawText: "xmxqwdv2md", maxResults: 100)),

            // 6. Full pinyin (exact / prefix / substring)
            ("pinyin_full_exact", SearchQuery(rawText: "xiangmuxuqiuwendang", maxResults: 100)),
            ("pinyin_full_polyphonic", SearchQuery(rawText: "chongqingyinhang", maxResults: 100)),
            ("pinyin_full_substring", SearchQuery(rawText: "shejiguifan", maxResults: 100)),

            // 7. Compact subsequence (ASCII & non-ASCII Unicode scalar)
            ("subsequence_ascii", SearchQuery(rawText: "appmgr", maxResults: 100)),
            ("subsequence_unicode_cjk", SearchQuery(rawText: "项需文", maxResults: 100)),

            // 8. Priority 7 pathMatch strict cases
            ("path_pure_dir_hit", SearchQuery(rawText: "deep_vault_dir", maxResults: 100)),
            ("path_dir_and_name_keyword", SearchQuery(rawText: "shared_token", maxResults: 100)),
            ("path_cross_slash_ascii", SearchQuery(rawText: "network/api", maxResults: 100)),
            ("path_cross_slash_chinese", SearchQuery(rawText: "模块/项目", maxResults: 100)),
            ("path_cross_slash_sub_readme", SearchQuery(rawText: "sub/readme", maxResults: 100)),
            ("path_nil_rel_fallback_prefix", SearchQuery(rawText: "edgecases/nilrel", maxResults: 100)),
            ("path_custom_override_outside", SearchQuery(rawText: "external_override", maxResults: 100)),

            // 9. Multi-term queries (2-term, 3-term, inline ext: + extensionFilters)
            ("multi_term_2", SearchQuery(rawText: "network handler", maxResults: 100)),
            ("multi_term_3_with_ext", SearchQuery(rawText: "ext:swift,md module service v2", extensionFilters: ["json"], maxResults: 100)),
            ("multi_term_chinese", SearchQuery(rawText: "ext:pdf 重庆 银行", maxResults: 100)),

            // 10. Extension-only filter query
            ("extension_only", SearchQuery(rawText: "", extensionFilters: ["md", "swift"], maxResults: 150)),

            // 11. Kind filters & hidden toggle
            ("kind_folders_hidden", SearchQuery(rawText: "mod", includeHidden: true, maxResults: 100, kindFilter: .folders)),
            ("kind_files_no_hidden", SearchQuery(rawText: "env", includeHidden: false, maxResults: 100, kindFilter: .files)),
            ("kind_all_with_hidden", SearchQuery(rawText: "hidden", includeHidden: true, maxResults: 100, kindFilter: .all)),

            // 12. Sort modes & foldersOnTop combinations
            ("sort_modified_folders_top", SearchQuery(rawText: "mod", includeHidden: true, maxResults: 120, kindFilter: .all, sortMode: .modifiedDate, foldersOnTop: true)),
            ("sort_modified_flat", SearchQuery(rawText: "mod", includeHidden: true, maxResults: 120, kindFilter: .all, sortMode: .modifiedDate, foldersOnTop: false)),
            ("sort_size_folders_top", SearchQuery(rawText: "mod", includeHidden: true, maxResults: 120, kindFilter: .all, sortMode: .fileSize, foldersOnTop: true)),
            ("sort_size_flat", SearchQuery(rawText: "mod", includeHidden: true, maxResults: 120, kindFilter: .all, sortMode: .fileSize, foldersOnTop: false)),
            ("sort_relevance_folders_top", SearchQuery(rawText: "alpha", includeHidden: true, maxResults: 120, kindFilter: .all, sortMode: .relevance, foldersOnTop: true))
        ]

        for (label, query) in queries {
            for (modeName, threshold) in [("serial", 100_000), ("parallel", 1)] {
                let legacyResults = scorer.score(
                    buckets: legacyBuckets,
                    query: query,
                    frecencyBonuses: frecencyBonuses,
                    parallelThreshold: threshold
                )
                let compactResults = scorer.score(
                    compactBuckets: compactBuckets,
                    query: query,
                    frecencyBonuses: frecencyBonuses,
                    parallelThreshold: threshold
                )

                XCTAssertEqual(
                    compactResults.count,
                    legacyResults.count,
                    "Result count mismatch for query '\(label)' (\(modeName))"
                )

                for i in 0..<min(compactResults.count, legacyResults.count) {
                    let c = compactResults[i]
                    let l = legacyResults[i]
                    XCTAssertEqual(
                        c.entry,
                        l.entry,
                        "Entry mismatch at index \(i) for query '\(label)' (\(modeName))"
                    )
                    XCTAssertEqual(
                        c.matchKind,
                        l.matchKind,
                        "MatchKind mismatch at index \(i) for query '\(label)' (\(modeName))"
                    )
                    XCTAssertEqual(
                        c.score,
                        l.score,
                        accuracy: 1e-9,
                        "Score mismatch at index \(i) for query '\(label)' (\(modeName))"
                    )
                }
            }
        }
    }

    // MARK: - 3. Overlay + Tombstone + Compaction Lifecycle

    func testOverlayTombstoneAndCompactionLifecycle() {
        let root = "/Workspace/Lifecycle"
        let basePrefix = root + "/"
        var reference: [FileEntry] = [
            makeStandardEntry(root: root, rel: "alpha.swift", size: 100, modifiedAt: 1000),
            makeStandardEntry(root: root, rel: "beta.md", size: 200, modifiedAt: 1010),
            makeStandardEntry(root: root, rel: "SubDir", isDirectory: true, isHidden: false, size: 0, modifiedAt: 1020),
            makeStandardEntry(root: root, rel: "SubDir/one.swift", size: 300, modifiedAt: 1030),
            makeStandardEntry(root: root, rel: "SubDir/Nested/two.swift", size: 400, modifiedAt: 1040),
            makeStandardEntry(root: root, rel: "SubDirExtra/keep.swift", size: 500, modifiedAt: 1050),
            makeStandardEntry(root: root, rel: ".HiddenDir", isDirectory: true, isHidden: true, size: 0, modifiedAt: 1060),
            makeStandardEntry(root: root, rel: "中文目录/项目需求文档.md", size: 600, modifiedAt: 1070),
            // Custom override inside the same bucket
            FileEntry(
                path: "/External/Outside/custom_item.txt",
                name: "CustomAlias.txt",
                nameLower: "customalias.txt",
                extLower: "txt",
                size: 777,
                modifiedAt: 1080,
                relativePathLower: "outside/custom_item.txt"
            )
        ]

        var compact = CompactFolderIndex.fromEntries(reference, basePrefix: basePrefix, compactionThreshold: 16)
        let originalBase = compact.base
        XCTAssertEqual(compact.liveCount, reference.count)
        XCTAssertFalse(compact.hasOverlay)

        // Verify directoryHiddenStatus on clean base
        let initialDirStatus = compact.directoryHiddenStatus(forPaths: [
            "/Workspace/Lifecycle/SubDir",
            "/Workspace/Lifecycle/.HiddenDir",
            "/Workspace/Lifecycle/alpha.swift",
            "/Workspace/Lifecycle/MissingDir"
        ])
        XCTAssertEqual(initialDirStatus, [
            "/Workspace/Lifecycle/SubDir": false,
            "/Workspace/Lifecycle/.HiddenDir": true
        ])

        // 1) Single file insert (fast path)
        let inserted = makeStandardEntry(root: root, rel: "gamma_new.swift", size: 888, modifiedAt: 2000)
        XCTAssertTrue(compact.applyIncrementalDelta(removedExact: [], removedPrefixes: [], upsertedByPath: [inserted.path: inserted]))
        reference.append(inserted)
        XCTAssertTrue(compact.base === originalBase, "Base must not be copied before compactionThreshold")
        XCTAssertTrue(compact.hasOverlay)
        XCTAssertEqual(compact.liveCount, reference.count)

        // Idempotent upsert of same overlay entry returns false
        XCTAssertFalse(compact.applyIncrementalDelta(removedExact: [], removedPrefixes: [], upsertedByPath: [inserted.path: inserted]))
        XCTAssertTrue(compact.base === originalBase)

        // 2) Single file modify (overwriting existing base record)
        let modifiedAlpha = makeStandardEntry(root: root, rel: "alpha.swift", size: 999, modifiedAt: 2050)
        XCTAssertTrue(compact.applyIncrementalDelta(removedExact: [], removedPrefixes: [], upsertedByPath: [modifiedAlpha.path: modifiedAlpha]))
        reference.removeAll { $0.path == modifiedAlpha.path }
        reference.append(modifiedAlpha)
        XCTAssertTrue(compact.base === originalBase)
        XCTAssertEqual(compact.liveCount, reference.count)

        // Idempotent upsert of identical base entry returns false
        let untouchedBeta = makeStandardEntry(root: root, rel: "beta.md", size: 200, modifiedAt: 1010)
        XCTAssertFalse(compact.applyIncrementalDelta(removedExact: [], removedPrefixes: [], upsertedByPath: [untouchedBeta.path: untouchedBeta]))
        XCTAssertTrue(compact.base === originalBase)

        // 3) Single file delete (soft-deleting a base record)
        XCTAssertTrue(compact.applyIncrementalDelta(removedExact: [untouchedBeta.path], removedPrefixes: [], upsertedByPath: [:]))
        reference.removeAll { $0.path == untouchedBeta.path }
        XCTAssertTrue(compact.base === originalBase)
        XCTAssertEqual(compact.liveCount, reference.count)

        // 4) Delete newly upserted overlay entry
        XCTAssertTrue(compact.applyIncrementalDelta(removedExact: [inserted.path], removedPrefixes: [], upsertedByPath: [:]))
        reference.removeAll { $0.path == inserted.path }
        XCTAssertTrue(compact.base === originalBase)
        XCTAssertEqual(compact.liveCount, reference.count)

        // 5) Directory prefix delete: add an overlay file inside SubDir first, then remove SubDir/ prefix
        let overlayInSubDir = makeStandardEntry(root: root, rel: "SubDir/overlay_child.swift", size: 321, modifiedAt: 2100)
        XCTAssertTrue(compact.applyIncrementalDelta(removedExact: [], removedPrefixes: [], upsertedByPath: [overlayInSubDir.path: overlayInSubDir]))
        reference.append(overlayInSubDir)
        XCTAssertTrue(compact.base === originalBase)

        let subDirPrefix = "/Workspace/Lifecycle/SubDir/"
        XCTAssertTrue(compact.applyIncrementalDelta(
            removedExact: ["/Workspace/Lifecycle/SubDir"],
            removedPrefixes: [subDirPrefix],
            upsertedByPath: [:]
        ))
        reference.removeAll { $0.path == "/Workspace/Lifecycle/SubDir" || $0.path.hasPrefix(subDirPrefix) }
        XCTAssertTrue(compact.base === originalBase)
        XCTAssertEqual(compact.liveCount, reference.count)
        // Sibling SubDirExtra must survive
        XCTAssertTrue(compact.allEntries().contains { $0.path == "/Workspace/Lifecycle/SubDirExtra/keep.swift" })
        XCTAssertEqual(Set(compact.allEntries()), Set(reference))

        // Verify search parity while overlay is active
        assertSearchParity(compact: compact, reference: reference, queries: [
            SearchQuery(rawText: "alpha", maxResults: 50),
            SearchQuery(rawText: "swift", maxResults: 50),
            SearchQuery(rawText: "xmxqwd", maxResults: 50),
            SearchQuery(rawText: "customalias", maxResults: 50)
        ])

        // 6) Trigger compaction by pushing overlay churn to >= compactionThreshold (16)
        var batchUpserts: [String: FileEntry] = [:]
        for i in 0..<15 {
            let entry = makeStandardEntry(root: root, rel: "Batch/item_\(i).swift", size: UInt64(100 + i), modifiedAt: Double(3000 + i))
            batchUpserts[entry.path] = entry
            reference.append(entry)
        }
        XCTAssertTrue(compact.applyIncrementalDelta(removedExact: [], removedPrefixes: [], upsertedByPath: batchUpserts))

        // Compaction must have rebuilt Base and cleared overlay
        XCTAssertFalse(compact.base === originalBase, "Compaction should rebuild Base once threshold is reached")
        XCTAssertFalse(compact.hasOverlay)
        XCTAssertTrue(compact.deletedBaseIndices.isEmpty)
        XCTAssertTrue(compact.upsertedByPath.isEmpty)
        XCTAssertEqual(compact.liveCount, reference.count)
        XCTAssertEqual(Set(compact.allEntries()), Set(reference))

        // Verify search parity after compaction (both serial & parallel)
        assertSearchParity(compact: compact, reference: reference, queries: [
            SearchQuery(rawText: "alpha", maxResults: 50),
            SearchQuery(rawText: "item", maxResults: 50),
            SearchQuery(rawText: "batch/item", maxResults: 50),
            SearchQuery(rawText: "xmxqwd", maxResults: 50),
            SearchQuery(rawText: "customalias", maxResults: 50),
            SearchQuery(rawText: "", extensionFilters: ["swift"], maxResults: 50)
        ])
    }

    func testFilteredAndContentEqualsWithAndWithoutOverlay() {
        let root = "/Workspace/FilterTest"
        let basePrefix = root + "/"
        let initialEntries: [FileEntry] = [
            makeStandardEntry(root: root, rel: "src/app.swift", size: 100, modifiedAt: 1000),
            makeStandardEntry(root: root, rel: "node_modules/pkg/index.js", size: 200, modifiedAt: 1010),
            makeStandardEntry(root: root, rel: "temp/cache.tmp", size: 300, modifiedAt: 1020),
            makeStandardEntry(root: root, rel: "docs/secret_notes.md", size: 400, modifiedAt: 1030),
            makeStandardEntry(root: root, rel: "docs/guide.md", size: 500, modifiedAt: 1040),
            FileEntry(
                path: "/Outside/custom_secret.txt",
                name: "custom_secret.txt",
                size: 600,
                modifiedAt: 1050,
                relativePathLower: nil
            )
        ]

        let rules = ExclusionRules(
            excludedFolders: ["node_modules"],
            excludedFilenames: ["*.tmp"],
            excludedKeywords: ["secret"]
        )
        let matcher = ExclusionMatcher(rules: rules)

        // 1. Clean compact index filtering
        let cleanCompact = CompactFolderIndex.fromEntries(initialEntries, basePrefix: basePrefix)
        let filteredClean = cleanCompact.filtered(using: matcher)
        let expectedClean = initialEntries.filter { entry in
            !matcher.isExcludedPrecomputed(
                normalizedPathLower: entry.pathLower,
                canonicalPathLower: entry.pathLower,
                nameLower: entry.nameLower,
                isDirectory: entry.isDirectory,
                relativePathLower: entry.relativePathLower
            )
        }
        XCTAssertEqual(Set(filteredClean.allEntries()), Set(expectedClean))
        XCTAssertFalse(filteredClean.hasOverlay)

        // 2. Overlay compact index filtering (with soft-deleted + upserted excluded/included entries)
        var overlayCompact = CompactFolderIndex.fromEntries(initialEntries, basePrefix: basePrefix, compactionThreshold: 64)
        let upsertedExcluded = makeStandardEntry(root: root, rel: "build/output.tmp", size: 50, modifiedAt: 2000)
        let upsertedIncluded = makeStandardEntry(root: root, rel: "src/new_feature.swift", size: 150, modifiedAt: 2010)
        overlayCompact.applyIncrementalDelta(
            removedExact: ["\(root)/docs/guide.md"],
            removedPrefixes: [],
            upsertedByPath: [
                upsertedExcluded.path: upsertedExcluded,
                upsertedIncluded.path: upsertedIncluded
            ]
        )
        XCTAssertTrue(overlayCompact.hasOverlay)

        let filteredOverlay = overlayCompact.filtered(using: matcher)
        let expectedOverlay = overlayCompact.allEntries().filter { entry in
            !matcher.isExcludedPrecomputed(
                normalizedPathLower: entry.pathLower,
                canonicalPathLower: entry.pathLower,
                nameLower: entry.nameLower,
                isDirectory: entry.isDirectory,
                relativePathLower: entry.relativePathLower
            )
        }
        XCTAssertEqual(Set(filteredOverlay.allEntries()), Set(expectedOverlay))
        XCTAssertFalse(filteredOverlay.hasOverlay)

        // 3. contentEquals tests
        let duplicateClean = CompactFolderIndex.fromEntries(initialEntries, basePrefix: basePrefix)
        XCTAssertTrue(cleanCompact.contentEquals(cleanCompact))
        XCTAssertTrue(cleanCompact.contentEquals(duplicateClean))

        // Different basePrefix but identical entries
        let differentPrefixClean = CompactFolderIndex.fromEntries(initialEntries, basePrefix: "/OtherPrefix/")
        XCTAssertTrue(cleanCompact.contentEquals(differentPrefixClean))

        // Clean vs Overlay with identical logical content (delete & re-upsert exact same entry)
        var logicalSameOverlay = CompactFolderIndex.fromEntries(initialEntries, basePrefix: basePrefix, compactionThreshold: 64)
        let modifiedThenRestored = makeStandardEntry(root: root, rel: "src/app.swift", size: 999, modifiedAt: 1000)
        logicalSameOverlay.applyIncrementalDelta(removedExact: [], removedPrefixes: [], upsertedByPath: [modifiedThenRestored.path: modifiedThenRestored])
        XCTAssertFalse(cleanCompact.contentEquals(logicalSameOverlay))
        logicalSameOverlay.applyIncrementalDelta(removedExact: [], removedPrefixes: [], upsertedByPath: [initialEntries[0].path: initialEntries[0]])
        XCTAssertTrue(logicalSameOverlay.hasOverlay)
        XCTAssertTrue(cleanCompact.contentEquals(logicalSameOverlay))
        XCTAssertTrue(logicalSameOverlay.contentEquals(cleanCompact))

        // Two overlay indices with same entries added in different order
        var overlayA = CompactFolderIndex.fromEntries(initialEntries, basePrefix: basePrefix, compactionThreshold: 64)
        var overlayB = CompactFolderIndex.fromEntries(initialEntries, basePrefix: basePrefix, compactionThreshold: 64)
        let extra1 = makeStandardEntry(root: root, rel: "z1.swift", size: 10, modifiedAt: 500)
        let extra2 = makeStandardEntry(root: root, rel: "z2.swift", size: 20, modifiedAt: 600)
        overlayA.applyIncrementalDelta(removedExact: [], removedPrefixes: [], upsertedByPath: [extra1.path: extra1])
        overlayA.applyIncrementalDelta(removedExact: [], removedPrefixes: [], upsertedByPath: [extra2.path: extra2])
        overlayB.applyIncrementalDelta(removedExact: [], removedPrefixes: [], upsertedByPath: [extra2.path: extra2])
        overlayB.applyIncrementalDelta(removedExact: [], removedPrefixes: [], upsertedByPath: [extra1.path: extra1])
        XCTAssertTrue(overlayA.contentEquals(overlayB))

        // Count mismatch
        XCTAssertFalse(overlayA.contentEquals(cleanCompact))
    }

    // MARK: - 4. Snapshot Bidirectional Compatibility

    func testSnapshotBidirectionalCompatibility() throws {
        let folder1 = IndexedFolder(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
            path: "/Users/demo/ProjectOne",
            displayName: "ProjectOne",
            addedAt: Date(timeIntervalSince1970: 1_710_000_123.456789)
        )
        let folder2 = IndexedFolder(
            id: UUID(uuidString: "66666666-7777-8888-9999-AAAAAAAAAAAA")!,
            path: "/Users/demo/EmptyFolder",
            displayName: "EmptyFolder",
            addedAt: Date(timeIntervalSince1970: 1_710_000_200.5)
        )
        let exclusions = ExclusionRules(
            excludedFolders: ["node_modules", ".git"],
            excludedFilenames: ["*.tmp", ".DS_Store"],
            excludedKeywords: ["private_secret"]
        )
        let savedAt = Date(timeIntervalSince1970: 1_712_345_678.987654)

        let root1 = folder1.path
        let entries1: [FileEntry] = [
            makeStandardEntry(root: root1, rel: "README.md", size: 1_024, modifiedAt: 1_712_345_000.123456),
            makeStandardEntry(root: root1, rel: "src/App/Main.swift", size: 0, modifiedAt: 0),
            makeStandardEntry(root: root1, rel: "文档/项目需求文档_v2.md", isHidden: false, size: 8_192, modifiedAt: 1_712_345_111.5, isDataless: true),
            makeStandardEntry(root: root1, rel: ".hidden_dir", isDirectory: true, isHidden: true, size: 0, modifiedAt: 1_712_345_222.25),
            // nil relativePathLower
            FileEntry(
                path: "\(root1)/legacy_nil_rel.txt",
                name: "legacy_nil_rel.txt",
                size: 42,
                modifiedAt: 1_712_345_333.75,
                relativePathLower: nil
            ),
            // All customOverride flags: isFullPath, hasCustomName, hasCustomNameLower, hasCustomExtLower, hasCustomRelativePathLower
            FileEntry(
                path: "/Outside/Path/raw_file.dat",
                name: "CustomDisplayName.BIN",
                nameLower: "weird_custom_lower",
                extLower: "customext",
                pinyinInitials: "cs",
                pinyinFull: "ceshi",
                isDirectory: false,
                isHidden: true,
                size: 9_999,
                modifiedAt: 1_712_345_444.875,
                isDataless: true,
                relativePathLower: "custom/rel/path"
            ),
            // Inside basePrefix with custom extLower & custom relativePathLower
            FileEntry(
                path: "\(root1)/special/File.TXT",
                name: "File.TXT",
                nameLower: "file.txt",
                extLower: "special_ext",
                size: 512,
                modifiedAt: 1_712_345_555.0,
                relativePathLower: "overridden/rel/file.txt"
            )
        ]

        let legacySnapshot = IndexSnapshot(
            folders: [folder1, folder2],
            exclusions: exclusions,
            entriesByFolder: [
                folder1.path: entries1,
                folder2.path: []
            ],
            savedAt: savedAt
        )

        // Direction 1: saveCompact -> legacy load()
        let compactURL = tempDirectory.appendingPathComponent("compact-to-legacy.bin")
        let compactStore = IndexSnapshotStore(snapshotURL: compactURL)
        let compactSnapshot = CompactIndexSnapshot(
            folders: [folder1, folder2],
            exclusions: exclusions,
            bucketsByFolder: [
                folder1.path: CompactFolderIndex.fromEntries(entries1, basePrefix: folder1.path + "/"),
                folder2.path: CompactFolderIndex.empty(basePrefix: folder2.path + "/")
            ],
            savedAt: savedAt
        )
        try compactStore.saveCompact(compactSnapshot)

        let loadedAsLegacy = try XCTUnwrap(try compactStore.load())
        XCTAssertEqual(loadedAsLegacy, legacySnapshot)

        // Direction 2a: legacy save() (BFSB binary) -> loadCompact()
        let legacyBinURL = tempDirectory.appendingPathComponent("legacy-bin-to-compact.bin")
        let legacyBinStore = IndexSnapshotStore(snapshotURL: legacyBinURL)
        try legacyBinStore.save(legacySnapshot)

        let loadedCompactFromBin = try XCTUnwrap(try legacyBinStore.loadCompact())
        XCTAssertEqual(loadedCompactFromBin.schemaVersion, legacySnapshot.schemaVersion)
        XCTAssertEqual(loadedCompactFromBin.folders, legacySnapshot.folders)
        XCTAssertEqual(loadedCompactFromBin.exclusions, legacySnapshot.exclusions)
        XCTAssertEqual(loadedCompactFromBin.savedAt, legacySnapshot.savedAt)
        XCTAssertEqual(loadedCompactFromBin.bucketsByFolder[folder1.path]?.allEntries(), entries1)
        XCTAssertEqual(loadedCompactFromBin.bucketsByFolder[folder2.path]?.allEntries(), [])

        // Direction 2b: legacy JSON v2 -> loadCompact()
        let legacyJSONURL = tempDirectory.appendingPathComponent("legacy-v2.json")
        let jsonData = try JSONEncoder().encode(legacySnapshot)
        try jsonData.write(to: legacyJSONURL)
        let legacyJSONStore = IndexSnapshotStore(snapshotURL: legacyJSONURL)

        let loadedCompactFromJSON = try XCTUnwrap(try legacyJSONStore.loadCompact())
        XCTAssertEqual(loadedCompactFromJSON.schemaVersion, legacySnapshot.schemaVersion)
        XCTAssertEqual(loadedCompactFromJSON.folders, legacySnapshot.folders)
        XCTAssertEqual(loadedCompactFromJSON.exclusions, legacySnapshot.exclusions)
        XCTAssertEqual(loadedCompactFromJSON.savedAt.timeIntervalSinceReferenceDate, legacySnapshot.savedAt.timeIntervalSinceReferenceDate, accuracy: 1e-6)
        XCTAssertEqual(loadedCompactFromJSON.bucketsByFolder[folder1.path]?.allEntries(), entries1)
        XCTAssertEqual(loadedCompactFromJSON.bucketsByFolder[folder2.path]?.allEntries(), [])

        // Direction 3: CompactFolderIndex with active overlay (soft-delete + modify + upsert + prefix delete) -> saveCompact -> loadCompact
        var overlayBucket = CompactFolderIndex.fromEntries(entries1, basePrefix: folder1.path + "/", compactionThreshold: 128)
        let upsertedNew = makeStandardEntry(root: root1, rel: "added_in_overlay.swift", size: 777, modifiedAt: 1_712_346_000.5)
        let modifiedReadme = makeStandardEntry(root: root1, rel: "README.md", size: 2_048, modifiedAt: 1_712_346_100.5)
        overlayBucket.applyIncrementalDelta(
            removedExact: ["\(root1)/.hidden_dir"],
            removedPrefixes: ["\(root1)/src/"],
            upsertedByPath: [
                upsertedNew.path: upsertedNew,
                modifiedReadme.path: modifiedReadme
            ]
        )
        XCTAssertTrue(overlayBucket.hasOverlay)
        let expectedLiveAfterOverlay = Set(overlayBucket.allEntries())

        let overlayURL = tempDirectory.appendingPathComponent("overlay-roundtrip.bin")
        let overlayStore = IndexSnapshotStore(snapshotURL: overlayURL)
        try overlayStore.saveCompact(
            CompactIndexSnapshot(
                folders: [folder1],
                exclusions: exclusions,
                bucketsByFolder: [folder1.path: overlayBucket],
                savedAt: savedAt
            )
        )

        let reloadedOverlay = try XCTUnwrap(try overlayStore.loadCompact())
        let reloadedBucket = try XCTUnwrap(reloadedOverlay.bucketsByFolder[folder1.path])
        XCTAssertFalse(reloadedBucket.hasOverlay)
        XCTAssertEqual(reloadedBucket.liveCount, expectedLiveAfterOverlay.count)
        XCTAssertEqual(Set(reloadedBucket.allEntries()), expectedLiveAfterOverlay)
    }

    // MARK: - 5. Code Review Regression Tests (Blockers 1-2 & Suggestions 1-5)

    /// Blocker 1: NFC vs NFD canonical equivalence for exact delete, update, prefix delete, and directoryHiddenStatus.
    func testBlocker1UnicodeCanonicalEquivalenceIncrementalAndHiddenStatus() {
        let root = "/Workspace/UnicodeRoot"
        let basePrefix = root + "/"

        let nfcFileName = "caf\u{00E9}.txt"        // NFC: café.txt
        let nfdFileName = "cafe\u{0301}.txt"       // NFD: cafe + combining acute
        let nfdFilePath = "\(root)/\(nfdFileName)"

        // 1) NFC base -> NFD exact delete -> liveCount == 0
        let initialNFC = makeStandardEntry(root: root, rel: nfcFileName, size: 100, modifiedAt: 1000)
        var compact = CompactFolderIndex.fromEntries([initialNFC], basePrefix: basePrefix, compactionThreshold: 64)
        XCTAssertEqual(compact.liveCount, 1)

        let deleted = compact.applyIncrementalDelta(
            removedExact: [nfdFilePath],
            removedPrefixes: [],
            upsertedByPath: [:]
        )
        XCTAssertTrue(deleted, "NFD exact removal must match NFC base entry")
        XCTAssertEqual(compact.liveCount, 0)

        // 2) Re-build NFC base -> NFD upsert update -> no duplicate, liveCount == 1
        compact = CompactFolderIndex.fromEntries([initialNFC], basePrefix: basePrefix, compactionThreshold: 64)
        let updatedNFD = makeStandardEntry(root: root, rel: nfdFileName, size: 256, modifiedAt: 2000)
        let updated = compact.applyIncrementalDelta(
            removedExact: [],
            removedPrefixes: [],
            upsertedByPath: [nfdFilePath: updatedNFD]
        )
        XCTAssertTrue(updated)
        XCTAssertEqual(compact.liveCount, 1, "NFD upsert must replace NFC base entry without duplicating")
        XCTAssertEqual(compact.allEntries().first?.size, 256)

        // Also test batch path (>4 items) with NFC base + NFD delta
        var batchEntries: [FileEntry] = [initialNFC]
        for i in 0..<6 {
            batchEntries.append(makeStandardEntry(root: root, rel: "ascii_\(i).txt", size: UInt64(i), modifiedAt: 1000))
        }
        var batchCompact = CompactFolderIndex.fromEntries(batchEntries, basePrefix: basePrefix, compactionThreshold: 64)
        var batchUpserts: [String: FileEntry] = [
            nfdFilePath: makeStandardEntry(root: root, rel: nfdFileName, size: 512, modifiedAt: 3000)
        ]
        for i in 0..<5 {
            let e = makeStandardEntry(root: root, rel: "ascii_\(i).txt", size: UInt64(100 + i), modifiedAt: 3000)
            batchUpserts[e.path] = e
        }
        XCTAssertTrue(batchCompact.applyIncrementalDelta(removedExact: [], removedPrefixes: [], upsertedByPath: batchUpserts))
        XCTAssertEqual(batchCompact.liveCount, batchEntries.count, "Batch NFD upsert must not duplicate NFC base record")

        // 3) NFC café/ subtree (2 descendants + 1 sibling) -> NFD café/ prefix delete
        let nfcDirName = "caf\u{00E9}"
        let nfdDirName = "cafe\u{0301}"
        let subtreeEntries: [FileEntry] = [
            makeStandardEntry(root: root, rel: nfcDirName, isDirectory: true, isHidden: true, size: 0, modifiedAt: 1000),
            makeStandardEntry(root: root, rel: "\(nfcDirName)/a.txt", size: 10, modifiedAt: 1001),
            makeStandardEntry(root: root, rel: "\(nfcDirName)/sub/b.txt", size: 20, modifiedAt: 1002),
            makeStandardEntry(root: root, rel: "\(nfcDirName)_sibling.txt", size: 30, modifiedAt: 1003),
            makeStandardEntry(root: root, rel: "visible_\(nfcDirName)", isDirectory: true, isHidden: false, size: 0, modifiedAt: 1004)
        ]
        var treeCompact = CompactFolderIndex.fromEntries(subtreeEntries, basePrefix: basePrefix, compactionThreshold: 64)

        // 4) directoryHiddenStatus cross-querying NFC base with NFD paths
        let hiddenStatus = treeCompact.directoryHiddenStatus(forPaths: [
            "\(root)/\(nfdDirName)",
            "\(root)/visible_\(nfdDirName)",
            "\(root)/\(nfdDirName)/a.txt"
        ])
        XCTAssertEqual(hiddenStatus["\(root)/\(nfdDirName)"], true)
        XCTAssertEqual(hiddenStatus["\(root)/visible_\(nfdDirName)"], false)
        XCTAssertNil(hiddenStatus["\(root)/\(nfdDirName)/a.txt"])

        // Delete NFC café/ subtree using NFD prefix (keep sibling + unrelated dir)
        let prefixRemoved = treeCompact.applyIncrementalDelta(
            removedExact: ["\(root)/\(nfdDirName)"],
            removedPrefixes: ["\(root)/\(nfdDirName)/"],
            upsertedByPath: [:]
        )
        XCTAssertTrue(prefixRemoved)
        let remainingPaths = Set(treeCompact.allEntries().map(\.path))
        XCTAssertEqual(remainingPaths, [
            "\(root)/\(nfcDirName)_sibling.txt",
            "\(root)/visible_\(nfcDirName)"
        ])

        // Also test prefix-only delete (no removedExact) on 2 descendants + 1 sibling
        let prefixOnlyEntries: [FileEntry] = [
            makeStandardEntry(root: root, rel: "\(nfcDirName)/a.txt", size: 10, modifiedAt: 1001),
            makeStandardEntry(root: root, rel: "\(nfcDirName)/sub/b.txt", size: 20, modifiedAt: 1002),
            makeStandardEntry(root: root, rel: "\(nfcDirName)_sibling.txt", size: 30, modifiedAt: 1003)
        ]
        var prefixOnlyCompact = CompactFolderIndex.fromEntries(prefixOnlyEntries, basePrefix: basePrefix, compactionThreshold: 64)
        XCTAssertTrue(prefixOnlyCompact.applyIncrementalDelta(
            removedExact: [],
            removedPrefixes: ["\(root)/\(nfdDirName)/"],
            upsertedByPath: [:]
        ))
        XCTAssertEqual(prefixOnlyCompact.liveCount, 1)
        XCTAssertEqual(prefixOnlyCompact.allEntries().map(\.path), ["\(root)/\(nfcDirName)_sibling.txt"])
    }

    /// Blocker 2: Byte-for-byte extension validation prevents NFC/NFD mismatch or `extLen > nameLowerLen` crashes.
    func testBlocker2CustomExtensionByteValidationAndOverflowGuard() {
        let root = "/r"
        let basePrefix = root + "/"

        // 1) NFC path/name `/r/a.é` with explicit NFD `extLower = "e\u{301}"` (3 bytes vs 2-byte NFC suffix)
        let nfcPath = "/r/a.\u{00E9}"
        let nfcName = "a.\u{00E9}"
        let nfdExt = "e\u{0301}"
        let mismatchedExtEntry = FileEntry(
            normalizedPath: nfcPath,
            name: nfcName,
            nameLower: nfcName,
            extLower: nfdExt,
            pinyinInitials: "",
            pinyinFull: "",
            isDirectory: false,
            isHidden: false,
            size: 123,
            modifiedAt: 1_700_000_000,
            isDataless: false,
            relativePathLower: nfcName
        )

        // 2) Extension longer than entire nameLower (would underflow `nameLowerLen - extLen` if accepted as standard)
        let overlyLongExtEntry = FileEntry(
            normalizedPath: "/r/a.b",
            name: "a.b",
            nameLower: "a.b",
            extLower: "superlongextension",
            pinyinInitials: "",
            pinyinFull: "",
            isDirectory: false,
            isHidden: false,
            size: 456,
            modifiedAt: 1_700_000_001,
            isDataless: false,
            relativePathLower: "a.b"
        )

        let entries = [mismatchedExtEntry, overlyLongExtEntry]
        let compact = CompactFolderIndex.fromEntries(entries, basePrefix: basePrefix)

        // Both must route to customOverrides so exact UTF-8 bytes are preserved and no negative slice occurs
        XCTAssertEqual(compact.base.customOverrides.count, 2)
        XCTAssertEqual(compact.materializeEntry(at: 0), mismatchedExtEntry)
        XCTAssertEqual(Array(compact.materializeEntry(at: 0).extLower.utf8), Array(nfdExt.utf8))
        XCTAssertEqual(compact.materializeEntry(at: 1), overlyLongExtEntry)
        XCTAssertEqual(compact.materializeEntry(at: 1).extLower, "superlongextension")

        // Search parity for `ext:é` between legacy and compact
        let query = SearchQuery(rawText: "ext:\u{00E9}", maxResults: 20)
        let legacyHits = scorer.score(buckets: [entries], query: query)
        let compactHits = scorer.score(compactBuckets: [compact], query: query)
        XCTAssertEqual(compactHits.count, 1)
        XCTAssertEqual(compactHits, legacyHits)
    }

    /// Suggestion 1: Combining-mark-leading filename inside a subdirectory round-trips through legacy `IndexSnapshotStore.load()`.
    func testSuggestion1CombiningMarkFilenameSnapshotLegacyCompatibility() throws {
        let folder = IndexedFolder(
            id: UUID(uuidString: "22222222-3333-4444-5555-666666666666")!,
            path: "/Users/demo/CombiningTest",
            displayName: "CombiningTest",
            addedAt: Date(timeIntervalSince1970: 1_715_000_000)
        )
        let combiningName = "\u{0301}report.txt"
        let relPath = "sub/\(combiningName)"
        let entry = FileEntry(
            normalizedPath: "\(folder.path)/\(relPath)",
            name: combiningName,
            nameLower: StringNormalization.precomposedLower(combiningName),
            extLower: "txt",
            pinyinInitials: "",
            pinyinFull: "",
            isDirectory: false,
            isHidden: false,
            size: 512,
            modifiedAt: 1_715_000_123,
            isDataless: false,
            relativePathLower: StringNormalization.precomposedLower(relPath)
        )

        let compactBucket = CompactFolderIndex.fromEntries([entry], basePrefix: folder.path + "/")
        XCTAssertEqual(compactBucket.base.customOverrides.count, 0, "Combining-mark filename should stay compact in memory")

        let url = tempDirectory.appendingPathComponent("combining-mark.bin")
        let store = IndexSnapshotStore(snapshotURL: url)
        try store.saveCompact(
            CompactIndexSnapshot(
                folders: [folder],
                exclusions: ExclusionRules(),
                bucketsByFolder: [folder.path: compactBucket],
                savedAt: Date(timeIntervalSince1970: 1_715_000_200)
            )
        )

        let legacyLoaded = try XCTUnwrap(try store.load())
        let loadedEntries = try XCTUnwrap(legacyLoaded.entriesByFolder[folder.path])
        XCTAssertEqual(loadedEntries.count, 1)
        XCTAssertEqual(loadedEntries[0].name, combiningName)
        XCTAssertEqual(Array(loadedEntries[0].name.utf8), Array(combiningName.utf8))
        XCTAssertEqual(loadedEntries[0], entry)
    }

    /// Suggestion 2: Trailing-space extension `"log.txt "` matches content search in both base and overlay states.
    func testSuggestion2TrailingSpaceExtensionContentSearchParity() async throws {
        // Direct UTF-8 classifier parity check
        for rawExt in ["txt ", " txt", ".txt", "TXT", "   txt   ", "", "   "] {
            var mutable = rawExt
            let utf8Category = mutable.withUTF8 { SupportedContentTypes.category(forLowercasedExtensionUTF8: $0) }
            let legacyCategory = SupportedContentTypes.category(forExtension: rawExt)
            XCTAssertEqual(utf8Category, legacyCategory, "Classifier mismatch for extension '\(rawExt)'")
        }

        let watchedDir = tempDirectory.appendingPathComponent("TrailingSpaceContent", isDirectory: true)
        let snapshotURL = tempDirectory.appendingPathComponent("trailing-space-snapshot.json")
        try FileManager.default.createDirectory(at: watchedDir, withIntermediateDirectories: true)

        // 1) Base state: file present before rebuildIndex()
        let baseFile = watchedDir.appendingPathComponent("log.txt ")
        try Data("base_trailing_space_needle_99\n".utf8).write(to: baseFile)

        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: watchedDir.path)],
            exclusions: ExclusionRules()
        )
        await engine.rebuildIndex()

        let baseHits = await engine.searchContent(
            SearchQuery(rawText: "base_trailing_space_needle_99", searchContent: true)
        )
        XCTAssertEqual(baseHits.map(\.entry.name), ["log.txt "])

        // 2) Overlay state: live file added after rebuildIndex() via FSEvents
        let overlayFile = watchedDir.appendingPathComponent("overlay_log.txt ")
        try Data("overlay_trailing_space_needle_88\n".utf8).write(to: overlayFile)

        let deadline = Date().addingTimeInterval(4.5)
        var overlayIndexed = false
        while Date() < deadline {
            let nameHits = await engine.search(SearchQuery(rawText: "overlay_log"))
            if nameHits.contains(where: { $0.entry.name == "overlay_log.txt " }) {
                overlayIndexed = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(overlayIndexed, "Timed out waiting for FSEvents overlay indexing of 'overlay_log.txt '")

        let overlayHits = await engine.searchContent(
            SearchQuery(rawText: "overlay_trailing_space_needle_88", searchContent: true)
        )
        XCTAssertEqual(overlayHits.map(\.entry.name), ["overlay_log.txt "])
    }

    /// Suggestions 3, 4 & 5: Batch O(N+M) upserts, zero-FileEntry compact contentEquals, and duplicate README.md path sort parity.
    func testSuggestions345BatchUpsertsCompactContentEqualsAndDuplicateNameSortParity() {
        let root = "/Workspace/BatchAndSort"
        let basePrefix = root + "/"

        // 1) Build 3,000-entry base and apply 1,000 batch upserts (mix of unchanged, modified, and new)
        var referenceByPath: [String: FileEntry] = [:]
        var baseEntries: [FileEntry] = []
        baseEntries.reserveCapacity(3_000)
        for i in 0..<3_000 {
            let dir = "pkg_\(i % 40)/sub_\(i % 7)"
            let entry = makeStandardEntry(
                root: root,
                rel: "\(dir)/file_\(i).swift",
                size: UInt64(100 + i),
                modifiedAt: Double(1_700_000_000 + i)
            )
            baseEntries.append(entry)
            referenceByPath[entry.path] = entry
        }

        var compact = CompactFolderIndex.fromEntries(baseEntries, basePrefix: basePrefix, compactionThreshold: 5_000)

        var batchUpserts: [String: FileEntry] = [:]
        batchUpserts.reserveCapacity(1_000)
        // 300 identical to base (must not churn overlay)
        for i in 0..<300 {
            let e = baseEntries[i]
            batchUpserts[e.path] = e
        }
        // 400 modified existing base records
        for i in 300..<700 {
            let dir = "pkg_\(i % 40)/sub_\(i % 7)"
            let modified = makeStandardEntry(
                root: root,
                rel: "\(dir)/file_\(i).swift",
                size: UInt64(99_000 + i),
                modifiedAt: Double(1_800_000_000 + i)
            )
            batchUpserts[modified.path] = modified
            referenceByPath[modified.path] = modified
        }
        // 300 brand-new files
        for i in 0..<300 {
            let added = makeStandardEntry(
                root: root,
                rel: "new_pkg_\(i % 10)/added_\(i).md",
                size: UInt64(500 + i),
                modifiedAt: Double(1_900_000_000 + i)
            )
            batchUpserts[added.path] = added
            referenceByPath[added.path] = added
        }

        let removedPaths: Set<String> = Set((700..<750).map { baseEntries[$0].path })
        for p in removedPaths {
            referenceByPath.removeValue(forKey: p)
        }

        let didMutate = compact.applyIncrementalDelta(
            removedExact: removedPaths,
            removedPrefixes: [],
            upsertedByPath: batchUpserts
        )
        XCTAssertTrue(didMutate)
        XCTAssertTrue(compact.hasOverlay)
        XCTAssertEqual(compact.liveCount, referenceByPath.count)
        // Unchanged 300 entries must not be moved into upsertedByPath
        XCTAssertEqual(compact.upsertedByPath.count, 700)

        // 2) Compact order-independent contentEquals (overlay vs freshly rebuilt clean index in shuffled order)
        let rebuiltShuffled = CompactFolderIndex.fromEntries(
            Array(referenceByPath.values),
            basePrefix: basePrefix
        )
        XCTAssertTrue(compact.contentEquals(rebuiltShuffled))
        XCTAssertTrue(rebuiltShuffled.contentEquals(compact))

        // Mutating 1 entry's size must make contentEquals return false
        var mutated = rebuiltShuffled
        let target = baseEntries[10]
        let altered = makeStandardEntry(
            root: root,
            rel: "pkg_\(10 % 40)/sub_\(10 % 7)/file_10.swift",
            size: target.size + 1,
            modifiedAt: target.modifiedAt
        )
        XCTAssertTrue(mutated.applyIncrementalDelta(removedExact: [], removedPrefixes: [], upsertedByPath: [altered.path: altered]))
        XCTAssertFalse(compact.contentEquals(mutated))
        XCTAssertFalse(mutated.contentEquals(compact))

        // 3) Large set of duplicate `README.md` across tricky directory boundaries (a/ vs a-b/ vs root vs mixed buckets)
        var readmeEntriesA: [FileEntry] = []
        var readmeEntriesB: [FileEntry] = []
        let trickyDirs = [
            "", "a", "a-b", "a/b", "a/b-c", "a_b", "a.b", "b", "docs", "docs-v2", "docs/api",
            "modules/core", "modules/core-extra", "modules/core/sub", "z"
        ]
        for idx in 0..<200 {
            let dir = trickyDirs[idx % trickyDirs.count]
            let sub = idx < trickyDirs.count ? dir : (dir.isEmpty ? "extra_\(idx)" : "\(dir)/tier_\(idx % 9)")
            let rel = sub.isEmpty ? "README.md" : "\(sub)/README.md"
            readmeEntriesA.append(makeStandardEntry(root: "/RepoA", rel: rel, size: 1_024, modifiedAt: 1_700_000_000))
        }
        for idx in 0..<60 {
            let dir = trickyDirs[idx % trickyDirs.count]
            let rel = dir.isEmpty ? "README.md" : "\(dir)/n\(idx)/README.md"
            readmeEntriesB.append(makeStandardEntry(root: "/RepoA-Extra", rel: rel, size: 1_024, modifiedAt: 1_700_000_000))
        }

        let compactA = CompactFolderIndex.fromEntries(readmeEntriesA, basePrefix: "/RepoA/")
        let compactB = CompactFolderIndex.fromEntries(readmeEntriesB, basePrefix: "/RepoA-Extra/")
        let readmeQuery = SearchQuery(rawText: "readme.md", maxResults: 300)

        for threshold in [100_000, 1] {
            let legacy = scorer.score(buckets: [readmeEntriesA, readmeEntriesB], query: readmeQuery, parallelThreshold: threshold)
            let actual = scorer.score(compactBuckets: [compactA, compactB], query: readmeQuery, parallelThreshold: threshold)
            XCTAssertEqual(actual.count, legacy.count)
            for i in 0..<min(actual.count, legacy.count) {
                XCTAssertEqual(actual[i].entry, legacy[i].entry, "Duplicate README.md path sort mismatch at \(i)")
                XCTAssertEqual(actual[i].score, legacy[i].score, accuracy: 1e-9)
            }
        }
    }

    // MARK: - 6. Round-2 Code Review Regression Tests

    /// Round-2 #1: ASCII query matching canonically equivalent non-ASCII record (U+212A Kelvin sign K == "K"),
    /// across single delete, single update, batch delete (5+ items), and small/batch (10+ paths) directoryHiddenStatus.
    func testRound2KelvinSignCrossASCIICanonicalEquivalenceAndBatchHiddenStatus() {
        let root = "/r"
        let basePrefix = root + "/"
        let kelvinFile = "\u{212A}.txt" // U+212A KELVIN SIGN, canonically equivalent to ASCII "K"
        let kelvinDir = "\u{212A}"

        // 1) Single delete: "/r/K.txt" deleted via ASCII "/r/K.txt"
        let kelvinEntry = makeStandardEntry(root: root, rel: kelvinFile, size: 100, modifiedAt: 1000)
        var compact = CompactFolderIndex.fromEntries([kelvinEntry], basePrefix: basePrefix, compactionThreshold: 64)
        XCTAssertTrue(compact.base.hasNonASCIINames)
        XCTAssertTrue(compact.applyIncrementalDelta(
            removedExact: ["/r/K.txt"],
            removedPrefixes: [],
            upsertedByPath: [:]
        ))
        XCTAssertEqual(compact.liveCount, 0)

        // 2) Single update: "/r/K.txt" updated via ASCII "/r/K.txt" (no duplicate)
        compact = CompactFolderIndex.fromEntries([kelvinEntry], basePrefix: basePrefix, compactionThreshold: 64)
        let asciiReplacement = makeStandardEntry(root: root, rel: "K.txt", size: 222, modifiedAt: 2000)
        XCTAssertTrue(compact.applyIncrementalDelta(
            removedExact: [],
            removedPrefixes: [],
            upsertedByPath: ["/r/K.txt": asciiReplacement]
        ))
        XCTAssertEqual(compact.liveCount, 1)
        XCTAssertEqual(compact.allEntries().first?.size, 222)

        // 3) Batch delete (5+ items): "/r/K.txt" + 5 ASCII siblings deleted with "/r/K.txt" in batch
        var batchEntries: [FileEntry] = [kelvinEntry]
        for i in 0..<5 {
            batchEntries.append(makeStandardEntry(root: root, rel: "sib_\(i).txt", size: UInt64(i), modifiedAt: 1000))
        }
        let survivor = makeStandardEntry(root: root, rel: "keep.txt", size: 99, modifiedAt: 1000)
        batchEntries.append(survivor)
        var batchCompact = CompactFolderIndex.fromEntries(batchEntries, basePrefix: basePrefix, compactionThreshold: 64)

        var batchRemovals: Set<String> = ["/r/K.txt"]
        for i in 0..<5 {
            batchRemovals.insert("/r/sib_\(i).txt")
        }
        XCTAssertTrue(batchCompact.applyIncrementalDelta(
            removedExact: batchRemovals,
            removedPrefixes: [],
            upsertedByPath: [:]
        ))
        XCTAssertEqual(batchCompact.liveCount, 1)
        XCTAssertEqual(batchCompact.allEntries().map(\.path), [survivor.path])

        // 4) directoryHiddenStatus: hidden dir "/r/K" queried via ASCII "/r/K" in both small (<=4) and batch (10+) modes
        var dirEntries: [FileEntry] = [
            makeStandardEntry(root: root, rel: kelvinDir, isDirectory: true, isHidden: true, size: 0, modifiedAt: 1000),
            makeStandardEntry(root: root, rel: "normal_dir", isDirectory: true, isHidden: false, size: 0, modifiedAt: 1001)
        ]
        for i in 0..<10 {
            dirEntries.append(makeStandardEntry(
                root: root,
                rel: "dir_\(i)",
                isDirectory: true,
                isHidden: (i % 2 == 0),
                size: 0,
                modifiedAt: Double(1010 + i)
            ))
        }
        let dirCompact = CompactFolderIndex.fromEntries(dirEntries, basePrefix: basePrefix, compactionThreshold: 64)

        let smallStatus = dirCompact.directoryHiddenStatus(forPaths: ["/r/K", "/r/normal_dir"])
        XCTAssertEqual(smallStatus["/r/K"], true)
        XCTAssertEqual(smallStatus["/r/normal_dir"], false)

        var batchQueryPaths: Set<String> = ["/r/K", "/r/normal_dir", "/r/missing_dir"]
        for i in 0..<10 {
            batchQueryPaths.insert("/r/dir_\(i)")
        }
        let batchStatus = dirCompact.directoryHiddenStatus(forPaths: batchQueryPaths)
        XCTAssertEqual(batchStatus["/r/K"], true, "Batch directoryHiddenStatus must match '/r/K' when queried via '/r/K'")
        XCTAssertEqual(batchStatus["/r/normal_dir"], false)
        XCTAssertNil(batchStatus["/r/missing_dir"])
        for i in 0..<10 {
            XCTAssertEqual(batchStatus["/r/dir_\(i)"], i % 2 == 0)
        }
    }

    /// Round-2 #2: Two independent Bases sharing identical `basePrefix` `/r/` where each assigns `dirID == 1`
    /// to different directories (`z` vs `a`) must still sort by full path (`a/README.md` before `z/README.md`).
    func testRound2CrossBucketSameBasePrefixDifferentDirID1SortParity() {
        let entryZ = makeStandardEntry(root: "/r", rel: "z/README.md", size: 100, modifiedAt: 1_700_000_000)
        let entryA = makeStandardEntry(root: "/r", rel: "a/README.md", size: 100, modifiedAt: 1_700_000_000)

        let compactZ = CompactFolderIndex.fromEntries([entryZ], basePrefix: "/r/")
        let compactA = CompactFolderIndex.fromEntries([entryA], basePrefix: "/r/")
        // Verify both independent Bases assigned parentDirID == 1
        XCTAssertEqual(compactZ.base.records[0].parentDirID, 1)
        XCTAssertEqual(compactA.base.records[0].parentDirID, 1)

        let query = SearchQuery(rawText: "readme", maxResults: 1)
        for threshold in [100_000, 1] {
            let legacy = scorer.score(buckets: [[entryZ], [entryA]], query: query, parallelThreshold: threshold)
            let actual = scorer.score(compactBuckets: [compactZ, compactA], query: query, parallelThreshold: threshold)
            XCTAssertEqual(actual.count, 1)
            XCTAssertEqual(actual[0].entry.path, "/r/a/README.md")
            XCTAssertEqual(actual, legacy)
        }
    }

    /// Round-2 #3: `contentEquals` treats canonically equivalent NFC vs NFD entries as equal (matching `FileEntry ==`).
    func testRound2ContentEqualsNFCvsNFDCanonicalEquivalence() {
        let nfcEntry = makeStandardEntry(root: "/r", rel: "caf\u{00E9}.txt", size: 512, modifiedAt: 1_700_000_000)
        let nfdEntry = makeStandardEntry(root: "/r", rel: "cafe\u{0301}.txt", size: 512, modifiedAt: 1_700_000_000)
        XCTAssertEqual(nfcEntry, nfdEntry)

        let compactNFC = CompactFolderIndex.fromEntries([nfcEntry], basePrefix: "/r/")
        let compactNFD = CompactFolderIndex.fromEntries([nfdEntry], basePrefix: "/r/")
        XCTAssertTrue(compactNFC.contentEquals(compactNFD))
        XCTAssertTrue(compactNFD.contentEquals(compactNFC))
    }

    /// Round-2 #4: Explicit NFD `extLower` on `/r/a.é` preserves exact UTF-8 byte length and search score
    /// across BFSB `saveCompact` -> `loadCompact` and `load()`.
    func testRound2BFSBCustomExtensionNFDByteFidelityAndScoreParity() throws {
        let folder = IndexedFolder(
            id: UUID(uuidString: "33333333-4444-5555-6666-777777777777")!,
            path: "/r",
            displayName: "r",
            addedAt: Date(timeIntervalSince1970: 1_715_000_000)
        )
        let nfcPath = "/r/a.\u{00E9}"
        let nfcName = "a.\u{00E9}"
        let nfdExt = "e\u{0301}" // 3 UTF-8 bytes vs 2-byte NFC "é"
        XCTAssertEqual(nfdExt.utf8.count, 3)

        let entry = FileEntry(
            normalizedPath: nfcPath,
            name: nfcName,
            nameLower: nfcName,
            extLower: nfdExt,
            pinyinInitials: "",
            pinyinFull: "",
            isDirectory: false,
            isHidden: false,
            size: 123,
            modifiedAt: 1_715_000_000,
            isDataless: false,
            relativePathLower: nfcName
        )

        let originalBucket = CompactFolderIndex.fromEntries([entry], basePrefix: "/r/")
        let url = tempDirectory.appendingPathComponent("nfd-ext-roundtrip.bin")
        let store = IndexSnapshotStore(snapshotURL: url)
        try store.saveCompact(
            CompactIndexSnapshot(
                folders: [folder],
                exclusions: ExclusionRules(),
                bucketsByFolder: [folder.path: originalBucket],
                savedAt: Date(timeIntervalSince1970: 1_715_000_001)
            )
        )

        let query = SearchQuery(rawText: "a", maxResults: 10)
        let expectedHits = scorer.score(buckets: [[entry]], query: query)
        XCTAssertEqual(expectedHits.count, 1)

        // 1) Reload via loadCompact()
        let reloadedCompact = try XCTUnwrap(try store.loadCompact())
        let reloadedBucket = try XCTUnwrap(reloadedCompact.bucketsByFolder[folder.path])
        let compactEntry = try XCTUnwrap(reloadedBucket.allEntries().first)
        XCTAssertEqual(compactEntry.extLower.utf8.count, 3)
        XCTAssertEqual(Array(compactEntry.extLower.utf8), Array(nfdExt.utf8))
        let compactHits = scorer.score(compactBuckets: [reloadedBucket], query: query)
        XCTAssertEqual(compactHits.count, 1)
        XCTAssertEqual(compactHits[0].score, expectedHits[0].score, accuracy: 1e-9)

        // 2) Reload via legacy load()
        let reloadedLegacy = try XCTUnwrap(try store.load())
        let legacyEntries = try XCTUnwrap(reloadedLegacy.entriesByFolder[folder.path])
        XCTAssertEqual(legacyEntries.count, 1)
        XCTAssertEqual(legacyEntries[0].extLower.utf8.count, 3)
        XCTAssertEqual(Array(legacyEntries[0].extLower.utf8), Array(nfdExt.utf8))
        let legacyHits = scorer.score(buckets: [legacyEntries], query: query)
        XCTAssertEqual(legacyHits.count, 1)
        XCTAssertEqual(legacyHits[0].score, expectedHits[0].score, accuracy: 1e-9)
    }

    /// Round-2 #5: Top-level directory starting with a Unicode combining mark (`/r/\u{0301}dir/`)
    /// must be completely deleted by `removedPrefixes: ["/r/\u{0301}dir/"]` without coalescing `/` + `\u{0301}`.
    func testRound2CombiningMarkTopLevelDirectoryPrefixDeletion() {
        let root = "/r"
        let basePrefix = root + "/"
        let combiningDir = "\u{0301}dir"
        let entries: [FileEntry] = [
            makeStandardEntry(root: root, rel: "\(combiningDir)/x.txt", size: 10, modifiedAt: 1000),
            makeStandardEntry(root: root, rel: "\(combiningDir)/nested/\u{0301}y.txt", size: 20, modifiedAt: 1001),
            makeStandardEntry(root: root, rel: "\(combiningDir)_keep/z.txt", size: 30, modifiedAt: 1002)
        ]

        var compact = CompactFolderIndex.fromEntries(entries, basePrefix: basePrefix, compactionThreshold: 64)
        XCTAssertEqual(compact.liveCount, 3)

        let changed = compact.applyIncrementalDelta(
            removedExact: [],
            removedPrefixes: ["/r/\(combiningDir)/"],
            upsertedByPath: [:]
        )
        XCTAssertTrue(changed)
        XCTAssertEqual(compact.liveCount, 1)
        XCTAssertEqual(compact.allEntries().map(\.path), ["/r/\(combiningDir)_keep/z.txt"])
    }

    // MARK: - Helpers

    private func makeStandardEntry(
        root: String,
        rel: String,
        isDirectory: Bool = false,
        isHidden: Bool = false,
        size: UInt64 = 128,
        modifiedAt: TimeInterval = 1_700_000_000,
        isDataless: Bool = false,
        includeRelativePathLower: Bool = true
    ) -> FileEntry {
        let fullPath = "\(root)/\(rel)"
        let name = (rel as NSString).lastPathComponent
        let pinyin = PinyinConverter.shared.convert(name)
        let relLower = includeRelativePathLower ? StringNormalization.precomposedLower(rel) : nil
        return FileEntry(
            path: fullPath,
            name: name,
            pinyinInitials: pinyin.initials,
            pinyinFull: pinyin.full,
            isDirectory: isDirectory,
            isHidden: isHidden,
            size: size,
            modifiedAt: modifiedAt,
            isDataless: isDataless,
            relativePathLower: relLower
        )
    }

    private func assertSearchParity(
        compact: CompactFolderIndex,
        reference: [FileEntry],
        queries: [SearchQuery],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for query in queries {
            for threshold in [100_000, 1] {
                let legacy = scorer.score(buckets: [reference], query: query, parallelThreshold: threshold)
                let actual = scorer.score(compactBuckets: [compact], query: query, parallelThreshold: threshold)
                XCTAssertEqual(actual.count, legacy.count, "Count mismatch for \(query.rawText)", file: file, line: line)
                for i in 0..<min(actual.count, legacy.count) {
                    XCTAssertEqual(actual[i].entry, legacy[i].entry, file: file, line: line)
                    XCTAssertEqual(actual[i].matchKind, legacy[i].matchKind, file: file, line: line)
                    XCTAssertEqual(actual[i].score, legacy[i].score, accuracy: 1e-9, file: file, line: line)
                }
            }
        }
    }

    private func makeDifferentialCorpus() -> ([[FileEntry]], [CompactFolderIndex], [String: Double]) {
        let root0 = "/Workspace/ProjectA"
        let root1 = "/Workspace/中文项目"
        let root2 = "/Users/demo/EdgeCases"

        var bucket0: [FileEntry] = []
        var bucket1: [FileEntry] = []
        var bucket2: [FileEntry] = []

        // Curated high-signal edge cases in bucket 0
        let curated0: [(String, Bool, Bool, UInt64, Double, Bool)] = [
            ("alpha", false, false, 120, 1_700_001_000, false),
            ("alpha.swift", false, false, 240, 1_700_002_000, false),
            ("AlphaManager.swift", false, false, 512, 1_700_003_000, false),
            ("README.md", false, false, 1_024, 1_700_004_000, false),
            ("Sub/readme_guide.md", false, false, 2_048, 1_700_005_000, false),
            ("SubDir/Network/API/V2/Handlers/service_handler.swift", false, false, 4_096, 1_700_006_000, false),
            ("SubDir/Network/API/V2/Handlers", true, false, 0, 1_700_006_500, false),
            ("deep_vault_dir/l2/l3/l4/l5/notes.txt", false, false, 300, 1_700_007_000, false),
            ("shared_token/sub/my_shared_token_file.txt", false, false, 600, 1_700_008_000, false),
            ("prefix_shared_token_dir/leaf.txt", false, false, 650, 1_700_008_100, false),
            ("report.md", false, false, 900, 1_700_009_000, false),
            ("report_final.md", false, false, 950, 1_700_009_100, false),
            ("report.tar.gz", false, false, 8_192, 1_700_009_200, false),
            ("archive_2026.tar.gz", false, false, 16_384, 1_700_009_300, false),
            (".env", false, true, 64, 1_700_009_400, false),
            (".hidden.txt", false, true, 128, 1_700_009_500, false),
            ("..foo", false, true, 32, 1_700_009_600, false),
            ("foo.", false, false, 48, 1_700_009_700, false),
            ("NO_EXTENSION_UPPER", false, false, 0, 0, true),
            ("ApplicationManager.swift", false, false, 3_333, 1_700_010_000, false),
            (String(repeating: "long_segment_", count: 16) + "tail.swift", false, false, 4096, 1_700_010_500, false)
        ]
        for (rel, isDir, isHidden, size, mod, dataless) in curated0 {
            bucket0.append(makeStandardEntry(
                root: root0,
                rel: rel,
                isDirectory: isDir,
                isHidden: isHidden,
                size: size,
                modifiedAt: mod,
                isDataless: dataless
            ))
        }

        // Bulk synthetic entries in bucket 0 (~900)
        let dirs0 = [
            "Sources/Core/Indexing",
            "Sources/Core/Matching/Sub",
            "Sources/UI/Components/Views",
            "Modules/Network/API/V2",
            "Modules/Storage/Cache/L1/L2",
            "Docs/Architecture/RFC"
        ]
        let exts0 = ["swift", "md", "json", "txt", "py", "tar.gz", ""]
        for i in 0..<900 {
            let dir = dirs0[i % dirs0.count]
            let ext = exts0[i % exts0.count]
            let isDir = (i % 25 == 0)
            let isHidden = (i % 37 == 0)
            let isDataless = (i % 41 == 0)
            let baseName: String
            switch i % 6 {
            case 0: baseName = "ModuleService_\(i)_v2"
            case 1: baseName = "ApplicationHandler_\(i)"
            case 2: baseName = "alpha_worker_\(i)"
            case 3: baseName = "UPPER_CONFIG_\(i)"
            case 4: baseName = "report_metrics_\(i)"
            default: baseName = "network_client_\(i)"
            }
            let fileName: String
            if isDir {
                fileName = isHidden ? ".\(baseName)_dir" : "\(baseName)_dir"
            } else if ext.isEmpty {
                fileName = isHidden ? ".\(baseName)" : baseName
            } else {
                fileName = isHidden ? ".\(baseName).\(ext)" : "\(baseName).\(ext)"
            }
            bucket0.append(makeStandardEntry(
                root: root0,
                rel: "\(dir)/\(fileName)",
                isDirectory: isDir,
                isHidden: isHidden,
                size: isDir ? 0 : UInt64((i * 137) % 100_000),
                modifiedAt: (i % 19 == 0) ? 0 : Double(1_700_000_000 + i * 60),
                isDataless: isDataless
            ))
        }

        // Bucket 1: Chinese, polyphonic, NFD decomposed, mixed Chinese-English (~450)
        let curated1: [(String, Bool, Bool)] = [
            ("项目需求文档_v2.md", false, false),
            ("Anything设计规范.md", false, false),
            ("重庆银行_对账单.pdf", false, false),
            ("重庆银行分行汇总.pdf", false, false),
            ("模块/项目/子目录/核心设计文档.md", false, false),
            ("模块/项目", true, false),
            ("Cafe\u{0301}_Resume\u{0301}.pdf", false, false),
            ("re\u{0301}sume\u{0301}_nfd_notes.txt", false, false),
            ("한글_文档.md", false, false),
            ("中文目录/隐藏配置/.隐藏文件.json", false, true)
        ]
        for (idx, item) in curated1.enumerated() {
            bucket1.append(makeStandardEntry(
                root: root1,
                rel: item.0,
                isDirectory: item.1,
                isHidden: item.2,
                size: item.1 ? 0 : UInt64(1_000 + idx * 512),
                modifiedAt: Double(1_705_000_000 + idx * 100)
            ))
        }
        let dirs1 = ["模块/项目/研发", "模块/财务/报表", "资料/产品/设计/草稿", "归档/2026/季度"]
        let chineseNames = ["项目需求文档", "系统架构设计", "财务对账报表", "重庆银行流水", "Anything规范", "API接口文档"]
        let exts1 = ["md", "pdf", "json", "swift", "txt"]
        for i in 0..<440 {
            let dir = dirs1[i % dirs1.count]
            let stem = chineseNames[i % chineseNames.count]
            let ext = exts1[i % exts1.count]
            let isDir = (i % 30 == 0)
            let name = isDir ? "\(stem)_目录_\(i)" : "\(stem)_v\(i % 5)_\(i).\(ext)"
            bucket1.append(makeStandardEntry(
                root: root1,
                rel: "\(dir)/\(name)",
                isDirectory: isDir,
                isHidden: (i % 43 == 0),
                size: isDir ? 0 : UInt64(500 + i * 97),
                modifiedAt: Double(1_705_100_000 + i * 30),
                isDataless: (i % 29 == 0)
            ))
        }

        // Bucket 2: nil relativePathLower + customOverride entries + filler (~250)
        for i in 0..<120 {
            bucket2.append(makeStandardEntry(
                root: root2,
                rel: "NilRel/sub_\(i % 6)/entry_\(i).swift",
                isDirectory: (i % 20 == 0),
                isHidden: (i % 17 == 0),
                size: UInt64(i * 64),
                modifiedAt: Double(1_708_000_000 + i * 10),
                includeRelativePathLower: false
            ))
        }
        for i in 0..<125 {
            bucket2.append(makeStandardEntry(
                root: root2,
                rel: "Standard/mod_\(i % 5)/file_\(i).md",
                size: UInt64(i * 80),
                modifiedAt: Double(1_708_100_000 + i * 15)
            ))
        }
        // 5 distinct customOverride entries
        bucket2.append(FileEntry(
            path: "/Outside/External/external_override_module.swift",
            name: "external_override_module.swift",
            size: 4096,
            modifiedAt: 1_709_000_001,
            relativePathLower: nil
        ))
        bucket2.append(FileEntry(
            path: "\(root2)/custom/raw_disk_name.txt",
            name: "CustomDisplayAlias.txt",
            size: 1024,
            modifiedAt: 1_709_000_002,
            relativePathLower: "custom/raw_disk_name.txt"
        ))
        bucket2.append(FileEntry(
            path: "\(root2)/custom/WeirdLower.md",
            name: "WeirdLower.md",
            nameLower: "override_alpha_lower.md",
            size: 2048,
            modifiedAt: 1_709_000_003,
            relativePathLower: "custom/weirdlower.md"
        ))
        bucket2.append(FileEntry(
            path: "\(root2)/custom/CustomExt.data",
            name: "CustomExt.data",
            extLower: "swift",
            size: 3072,
            modifiedAt: 1_709_000_004,
            relativePathLower: "custom/customext.data"
        ))
        bucket2.append(FileEntry(
            path: "\(root2)/custom/CustomRel.txt",
            name: "CustomRel.txt",
            size: 512,
            modifiedAt: 1_709_000_005,
            relativePathLower: "virtual/network/api/customrel.txt"
        ))

        let legacyBuckets = [bucket0, bucket1, bucket2]
        let compactBuckets = [
            CompactFolderIndex.fromEntries(bucket0, basePrefix: root0 + "/"),
            CompactFolderIndex.fromEntries(bucket1, basePrefix: root1 + "/"),
            CompactFolderIndex.fromEntries(bucket2, basePrefix: root2 + "/")
        ]

        let frecencyBonuses: [String: Double] = [
            "\(root0)/alpha.swift": 42.5,
            "\(root0)/SubDir/Network/API/V2/Handlers/service_handler.swift": 18.0,
            "\(root1)/项目需求文档_v2.md": 55.0,
            "\(root1)/重庆银行_对账单.pdf": 30.0,
            "\(root2)/NilRel/sub_0/entry_0.swift": 25.0,
            "/Outside/External/external_override_module.swift": 33.0
        ]

        return (legacyBuckets, compactBuckets, frecencyBonuses)
    }
}
