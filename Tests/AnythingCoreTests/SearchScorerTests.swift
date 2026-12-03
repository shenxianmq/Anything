import Foundation
import XCTest
@testable import AnythingCore

final class SearchScorerTests: XCTestCase {
    private let scorer = SearchScorer()

    private func makeEntry(
        path: String,
        name: String? = nil,
        isDirectory: Bool = false,
        isHidden: Bool = false
    ) -> FileEntry {
        let resolvedName = name ?? URL(fileURLWithPath: path).lastPathComponent
        let pinyin = PinyinConverter.shared.convert(resolvedName)
        return FileEntry(
            path: path,
            name: resolvedName,
            pinyinInitials: pinyin.initials,
            pinyinFull: pinyin.full,
            isDirectory: isDirectory,
            isHidden: isHidden
        )
    }

    func testMatchKindRankingOrderAndTieBreaking() {
        let entries = [
            makeEntry(path: "/workspace/alpha/notes.txt", name: "notes.txt"),
            makeEntry(path: "/workspace/alpha/alpha.swift", name: "alpha.swift"),
            makeEntry(path: "/workspace/alpha/alpha", name: "alpha"),
            makeEntry(path: "/workspace/alpha/my_alpha_helper.swift", name: "my_alpha_helper.swift"),
            makeEntry(path: "/workspace/other/中文阿尔法.txt", name: "中文阿尔法.txt")
        ]

        let results = scorer.score(entries: entries, query: SearchQuery(rawText: "alpha"))
        XCTAssertEqual(results.map(\.entry.name), [
            "alpha",
            "alpha.swift",
            "my_alpha_helper.swift",
            "notes.txt"
        ])
        XCTAssertEqual(results.map(\.matchKind), [
            .exactName,
            .prefixName,
            .substringName,
            .pathMatch
        ])

        // Deterministic tie-breaking: shorter name first, then lexicographical
        let tieEntries = [
            makeEntry(path: "/b/item_bb.txt"),
            makeEntry(path: "/a/item_aa.txt"),
            makeEntry(path: "/c/item_long_name.txt")
        ]
        let tieResults = scorer.score(entries: tieEntries, query: SearchQuery(rawText: "item"))
        XCTAssertEqual(tieResults.map(\.entry.name), [
            "item_aa.txt",
            "item_bb.txt",
            "item_long_name.txt"
        ])
    }

    func testPinyinInitialsFullPinyinAndHybridMatching() {
        let doc = makeEntry(path: "/docs/项目需求文档_v2.md")
        let spec = makeEntry(path: "/docs/Anything设计规范.md")
        let bank = makeEntry(path: "/docs/银行对账单.pdf")
        let noise = makeEntry(path: "/docs/example_analyzer.swift")
        let entries = [doc, spec, bank, noise]

        let initialMatches = scorer.score(entries: entries, query: SearchQuery(rawText: "xmxqwd"))
        XCTAssertEqual(initialMatches.first?.entry.name, "项目需求文档_v2.md")
        XCTAssertEqual(initialMatches.first?.matchKind, .pinyinInitials)

        let hybridTail = scorer.score(entries: entries, query: SearchQuery(rawText: "xmxqwdv2md"))
        XCTAssertEqual(hybridTail.first?.entry.name, "项目需求文档_v2.md")
        XCTAssertEqual(hybridTail.first?.matchKind, .pinyinInitials)

        let hybridHead = scorer.score(entries: entries, query: SearchQuery(rawText: "anythingsjgf"))
        XCTAssertEqual(hybridHead.first?.entry.name, "Anything设计规范.md")
        XCTAssertEqual(hybridHead.first?.matchKind, .pinyinInitials)

        let mixedInitials = scorer.score(entries: entries, query: SearchQuery(rawText: "asjgf"))
        XCTAssertEqual(mixedInitials.first?.entry.name, "Anything设计规范.md")
        XCTAssertEqual(mixedInitials.first?.matchKind, .pinyinInitials)

        let polyphoneInitials = scorer.score(entries: entries, query: SearchQuery(rawText: "yhdzd"))
        XCTAssertEqual(polyphoneInitials.first?.entry.name, "银行对账单.pdf")

        let fullPinyin = scorer.score(entries: entries, query: SearchQuery(rawText: "yinhangduizhangdan"))
        XCTAssertEqual(fullPinyin.first?.entry.name, "银行对账单.pdf")
        XCTAssertEqual(fullPinyin.first?.matchKind, .pinyinFull)

        // Subsequence match accepts compact boundary match and rejects sparse noise
        let subseqHit = scorer.score(entries: entries, query: SearchQuery(rawText: "anthng"))
        XCTAssertEqual(subseqHit.first?.entry.name, "Anything设计规范.md")

        let subseqNoise = scorer.score(entries: entries, query: SearchQuery(rawText: "xyz"))
        XCTAssertTrue(subseqNoise.isEmpty)
    }

    func testExtensionFilteringInlineAndArrayPlusHiddenToggleAndMaxResults() {
        let entries = [
            makeEntry(path: "/root/report.pdf"),
            makeEntry(path: "/root/report.md"),
            makeEntry(path: "/root/notes.txt"),
            makeEntry(path: "/root/report_dir", isDirectory: true),
            makeEntry(path: "/root/.hidden_report.pdf", isHidden: true),
            makeEntry(path: "/root/other.json")
        ]

        // Hidden excluded by default, included when toggled on
        let hiddenOff = scorer.score(entries: entries, query: SearchQuery(rawText: "report", includeHidden: false))
        XCTAssertFalse(hiddenOff.contains(where: { $0.entry.name == ".hidden_report.pdf" }))

        let hiddenOn = scorer.score(entries: entries, query: SearchQuery(rawText: "report", includeHidden: true))
        XCTAssertTrue(hiddenOn.contains(where: { $0.entry.name == ".hidden_report.pdf" }))

        // extensionFilters normalizes leading dots and case, excludes directories
        let extArray = scorer.score(
            entries: entries,
            query: SearchQuery(rawText: "report", extensionFilters: [".MD", "pdf"])
        )
        XCTAssertEqual(Set(extArray.map(\.entry.name)), ["report.md", "report.pdf"])

        // Inline ext: token + term
        let inlineExt = scorer.score(entries: entries, query: SearchQuery(rawText: "ext:pdf report"))
        XCTAssertEqual(inlineExt.map(\.entry.name), ["report.pdf"])

        // Extension-only query
        let extOnly = scorer.score(entries: entries, query: SearchQuery(rawText: "ext:md,txt"))
        XCTAssertEqual(Set(extOnly.map(\.entry.name)), ["report.md", "notes.txt"])
        XCTAssertTrue(extOnly.allSatisfy { $0.matchKind == .extensionOnly })

        // maxResults cap & zero
        let capped = scorer.score(entries: entries, query: SearchQuery(rawText: "report", includeHidden: true, maxResults: 2))
        XCTAssertEqual(capped.count, 2)

        let zeroCap = scorer.score(entries: entries, query: SearchQuery(rawText: "report", maxResults: 0))
        XCTAssertTrue(zeroCap.isEmpty)
    }

    func testScoring5000EntriesUnder50Ms() {
        var entries: [FileEntry] = []
        entries.reserveCapacity(5_000)
        for i in 0..<5_000 {
            let name = i == 4_321 ? "项目需求文档_v2.md" : "module_component_\(i).swift"
            entries.append(makeEntry(path: "/workspace/src/\(name)", name: name))
        }

        let start = DispatchTime.now().uptimeNanoseconds
        let results = scorer.score(entries: entries, query: SearchQuery(rawText: "xmxqwd ext:md"))
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0

        XCTAssertEqual(results.first?.entry.name, "项目需求文档_v2.md")
        XCTAssertLessThan(elapsedMs, 50.0)
    }

    func testDirectNFDFileEntryMatchesNFCQueryAndHybridStem() {
        let nfdName = "cafe\u{0301}_note.txt"
        let directNFDEntry = FileEntry(
            path: "/docs/\(nfdName)",
            name: nfdName
        )
        let nfcHits = scorer.score(entries: [directNFDEntry], query: SearchQuery(rawText: "caf\u{00E9}"))
        XCTAssertEqual(nfcHits.count, 1)
        XCTAssertEqual(nfcHits.first?.entry.name, nfdName)

        let liveDoc = makeEntry(path: "/docs/动态文档_live.md")
        let hybridStemHits = scorer.score(entries: [liveDoc], query: SearchQuery(rawText: "dtwdlive"))
        XCTAssertEqual(hybridStemHits.first?.entry.name, "动态文档_live.md")
        XCTAssertEqual(hybridStemHits.first?.matchKind, .pinyinInitials)

        let hybridExtHits = scorer.score(entries: [liveDoc], query: SearchQuery(rawText: "dtwdlivemd"))
        XCTAssertEqual(hybridExtHits.first?.entry.name, "动态文档_live.md")
    }

    func testParallelScoringMatchesSequentialScoringExactly() {
        var entries: [FileEntry] = []
        entries.reserveCapacity(2_500)

        for i in 0..<2_500 {
            let bucket = i % 7
            let isHidden = (i % 19 == 0)
            let name: String
            switch bucket {
            case 0:
                name = "项目需求文档_\(i).md"
            case 1:
                name = "Anything设计规范_\(i).md"
            case 2:
                name = "ApplicationManager_\(i).swift"
            case 3:
                name = "alpha_component_\(i).py"
            case 4:
                name = "notes_overview_\(i).txt"
            case 5:
                name = "财务报表_\(i).json"
            default:
                name = "动态文档_live_\(i).md"
            }
            let fullName = isHidden ? ".\(name)" : name
            let dir = "/workspace/BenchRoot/dept_\(i % 12)/\(i % 2 == 0 ? "nested" : "flat")"
            entries.append(makeEntry(path: "\(dir)/\(fullName)", name: fullName, isHidden: isHidden))
        }

        let queries = [
            SearchQuery(rawText: "a", maxResults: 50),
            SearchQuery(rawText: "am", maxResults: 100),
            SearchQuery(rawText: "app", maxResults: 25),
            SearchQuery(rawText: "xmxqwd", maxResults: 40),
            SearchQuery(rawText: "anythingsjgf", maxResults: 30),
            SearchQuery(rawText: "dtwdlive", maxResults: 20),
            SearchQuery(rawText: "anthng", maxResults: 15),
            SearchQuery(rawText: "ext:md,json", maxResults: 75),
            SearchQuery(rawText: "ext:swift manager", includeHidden: true, maxResults: 60),
            SearchQuery(rawText: "alpha nested", includeHidden: false, maxResults: 10),
            SearchQuery(rawText: "benchroot", includeHidden: true, maxResults: 5_000),
            SearchQuery(rawText: "never_matches_anything_xyz", maxResults: 100)
        ]

        for query in queries {
            let sequential = scorer.score(entries: entries, query: query, parallelThreshold: .max)
            let parallel = scorer.score(entries: entries, query: query, parallelThreshold: 1_024)
            XCTAssertEqual(parallel, sequential, "Mismatch for query '\(query.rawText)'")
        }
    }

    func testRelativePathLowerScopesPathMatchAndFallsBackToPathLowerWhenNil() {
        let scopedEntry = FileEntry(
            path: "/Users/alice/DeepAncestor/Repo/Sources/Network/APIClient.swift",
            name: "APIClient.swift",
            relativePathLower: "sources/network/apiclient.swift"
        )
        let emptyRelEntry = FileEntry(
            path: "/Users/alice/DeepAncestor/Repo",
            name: "Repo",
            isDirectory: true,
            relativePathLower: ""
        )
        let fallbackEntry = FileEntry(
            path: "/Users/alice/DeepAncestor/Repo/notes.txt",
            name: "notes.txt",
            relativePathLower: nil
        )

        // Ancestor components outside relativePathLower must not trigger .pathMatch when relativePathLower is present
        let ancestorHits = scorer.score(
            entries: [scopedEntry, emptyRelEntry],
            query: SearchQuery(rawText: "deepancestor")
        )
        XCTAssertTrue(ancestorHits.isEmpty)

        // Empty relativePathLower must be handled safely without matching or crashing
        let emptyHits = scorer.score(
            entries: [emptyRelEntry],
            query: SearchQuery(rawText: "alice")
        )
        XCTAssertTrue(emptyHits.isEmpty)

        // Intra-root relative subpath still matches via .pathMatch
        let intraRootHits = scorer.score(
            entries: [scopedEntry],
            query: SearchQuery(rawText: "network/api")
        )
        XCTAssertEqual(intraRootHits.map(\.entry.name), ["APIClient.swift"])
        XCTAssertEqual(intraRootHits.first?.matchKind, .pathMatch)

        // Direct SearchScorer calls with relativePathLower == nil continue to fall back to pathLower
        let fallbackHits = scorer.score(
            entries: [fallbackEntry],
            query: SearchQuery(rawText: "deepancestor")
        )
        XCTAssertEqual(fallbackHits.map(\.entry.name), ["notes.txt"])
        XCTAssertEqual(fallbackHits.first?.matchKind, .pathMatch)
    }

    func testSingleCJKCharDoesNotByteSplitAcrossUnrelatedCharacters() {
        let entries = [
            makeEntry(path: "/test/一卭.txt", name: "一卭.txt"),
            makeEntry(path: "/test/一二卭.txt", name: "一二卭.txt"),
            makeEntry(path: "/test/一三.txt", name: "一三.txt"),
            makeEntry(path: "/docs/Anything设计规范.md", name: "Anything设计规范.md")
        ]

        // Single CJK character must not match UTF-8 bytes across unrelated characters
        let falseHits = scorer.score(entries: entries, query: SearchQuery(rawText: "中"))
        XCTAssertTrue(falseHits.isEmpty)

        // Multi-scalar CJK query must match scalar-by-scalar without matching unrelated characters
        let falseMultiHits = scorer.score(entries: entries, query: SearchQuery(rawText: "一二"))
        XCTAssertEqual(falseMultiHits.map(\.entry.name), ["一二卭.txt"])

        let scalarSubseqHits = scorer.score(entries: entries, query: SearchQuery(rawText: "设规"))
        XCTAssertEqual(scalarSubseqHits.map(\.entry.name), ["Anything设计规范.md"])

        // ASCII subsequence matching continues to work accurately
        let asciiSubseqHits = scorer.score(entries: entries, query: SearchQuery(rawText: "anthng"))
        XCTAssertEqual(asciiSubseqHits.map(\.entry.name), ["Anything设计规范.md"])
    }

    func testEntryKindFilterAcrossAllBranchesAndParallelScoring() {
        let entries = [
            makeEntry(path: "/workspace/项目资料", name: "项目资料", isDirectory: true),
            makeEntry(path: "/workspace/项目资料/项目周报.md", name: "项目周报.md", isDirectory: false),
            makeEntry(path: "/workspace/report_dir", name: "report_dir", isDirectory: true),
            makeEntry(path: "/workspace/report.md", name: "report.md", isDirectory: false),
            makeEntry(path: "/workspace/nested/alpha_report_dir", name: "alpha_report_dir", isDirectory: true),
            makeEntry(path: "/workspace/nested/alpha_report.swift", name: "alpha_report.swift", isDirectory: false)
        ]

        // Single-term query
        let allReport = scorer.score(entries: entries, query: SearchQuery(rawText: "report", kindFilter: .all))
        XCTAssertEqual(Set(allReport.map(\.entry.name)), ["report_dir", "report.md", "alpha_report_dir", "alpha_report.swift"])

        let foldersReport = scorer.score(entries: entries, query: SearchQuery(rawText: "report", kindFilter: .folders))
        XCTAssertEqual(Set(foldersReport.map(\.entry.name)), ["report_dir", "alpha_report_dir"])
        XCTAssertTrue(foldersReport.allSatisfy(\.entry.isDirectory))

        let filesReport = scorer.score(entries: entries, query: SearchQuery(rawText: "report", kindFilter: .files))
        XCTAssertEqual(Set(filesReport.map(\.entry.name)), ["report.md", "alpha_report.swift"])
        XCTAssertTrue(filesReport.allSatisfy { !$0.entry.isDirectory })

        // Pinyin initials + kindFilter
        let pinyinFolders = scorer.score(entries: entries, query: SearchQuery(rawText: "xm", kindFilter: .folders))
        XCTAssertEqual(pinyinFolders.map(\.entry.name), ["项目资料"])

        let pinyinFiles = scorer.score(entries: entries, query: SearchQuery(rawText: "xm", kindFilter: .files))
        XCTAssertEqual(pinyinFiles.map(\.entry.name), ["项目周报.md"])

        // Multi-term query + kindFilter
        let multiFolders = scorer.score(entries: entries, query: SearchQuery(rawText: "alpha report", kindFilter: .folders))
        XCTAssertEqual(multiFolders.map(\.entry.name), ["alpha_report_dir"])

        let multiFiles = scorer.score(entries: entries, query: SearchQuery(rawText: "alpha report", kindFilter: .files))
        XCTAssertEqual(multiFiles.map(\.entry.name), ["alpha_report.swift"])

        // Extension-only query + kindFilter
        let extFolders = scorer.score(entries: entries, query: SearchQuery(rawText: "ext:md", kindFilter: .folders))
        XCTAssertTrue(extFolders.isEmpty)

        let extFiles = scorer.score(entries: entries, query: SearchQuery(rawText: "ext:md", kindFilter: .files))
        XCTAssertEqual(Set(extFiles.map(\.entry.name)), ["项目周报.md", "report.md"])

        // Parallel scoring matches sequential scoring for all kindFilter modes
        var bulk: [FileEntry] = []
        bulk.reserveCapacity(1_400)
        for i in 0..<1_400 {
            let isDir = (i % 3 == 0)
            let name = isDir ? "target_folder_\(i)" : "target_file_\(i).swift"
            bulk.append(makeEntry(path: "/bulk/\(name)", name: name, isDirectory: isDir))
        }
        for filter in EntryKindFilter.allCases {
            let query = SearchQuery(rawText: "target", maxResults: 50, kindFilter: filter)
            let seq = scorer.score(entries: bulk, query: query, parallelThreshold: .max)
            let par = scorer.score(entries: bulk, query: query, parallelThreshold: 256)
            XCTAssertEqual(par, seq)
            XCTAssertTrue(par.allSatisfy { filter.matches(isDirectory: $0.entry.isDirectory) })
        }
    }

    func testBucketedScoringMatchesSingleArrayScoringAcrossSequentialAndParallel() {
        var allEntries: [FileEntry] = []
        var bucket1: [FileEntry] = []
        var bucket2: [FileEntry] = []
        var bucket3: [FileEntry] = []

        for i in 0..<1_500 {
            let name: String
            switch i % 3 {
            case 0:
                name = "ApplicationManager_\(i).swift"
            case 1:
                name = "项目方案_\(i).md"
            default:
                name = "alpha_module_\(i).txt"
            }
            let entry = makeEntry(path: "/root\(i % 3)/sub/\(name)", name: name)
            allEntries.append(entry)
            switch i % 3 {
            case 0: bucket1.append(entry)
            case 1: bucket2.append(entry)
            default: bucket3.append(entry)
            }
        }

        let buckets = [bucket1, bucket2, bucket3]
        let queries = [
            SearchQuery(rawText: "alpha", maxResults: 30),
            SearchQuery(rawText: "xmfa", maxResults: 25),
            SearchQuery(rawText: "ext:swift manager", maxResults: 40),
            SearchQuery(rawText: "ext:md", maxResults: 50, sortMode: .fileSize)
        ]

        for query in queries {
            let flatExpected = scorer.score(entries: allEntries, query: query, parallelThreshold: .max)
            let bucketedSeq = scorer.score(buckets: buckets, query: query, parallelThreshold: .max)
            let bucketedPar = scorer.score(buckets: buckets, query: query, parallelThreshold: 256)
            XCTAssertEqual(bucketedSeq, flatExpected)
            XCTAssertEqual(bucketedPar, flatExpected)
        }
    }
}
