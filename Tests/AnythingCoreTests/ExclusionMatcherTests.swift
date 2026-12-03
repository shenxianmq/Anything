import Foundation
import XCTest
@testable import AnythingCore

final class ExclusionMatcherTests: XCTestCase {
    func testAbsoluteFolderPrefixBoundaryAndVarCanonicalAlignment() {
        let rules = ExclusionRules(
            excludedFolders: [
                "/foo/bar/",
                "/var/folders/demo/secret",
                "/private/var/folders/demo/canonical_only"
            ]
        )
        let matcher = ExclusionMatcher(rules: rules)

        // Exact & nested match, but NOT sibling prefix /foo/bar2
        XCTAssertTrue(matcher.isExcluded(path: "/foo/bar", name: "bar", isDirectory: true))
        XCTAssertTrue(matcher.isExcluded(path: "/foo/bar/item.txt", name: "item.txt", isDirectory: false))
        XCTAssertFalse(matcher.isExcluded(path: "/foo/bar2", name: "bar2", isDirectory: true))
        XCTAssertFalse(matcher.isExcluded(path: "/foo/bar2/item.txt", name: "item.txt", isDirectory: false))

        // /var <-> /private/var bidirectional alignment
        XCTAssertTrue(matcher.isExcluded(path: "/private/var/folders/demo/secret", name: "secret", isDirectory: true))
        XCTAssertTrue(matcher.isExcluded(path: "/private/var/folders/demo/secret/doc.pdf", name: "doc.pdf", isDirectory: false))
        XCTAssertTrue(matcher.isExcluded(path: "/var/folders/demo/canonical_only/a.txt", name: "a.txt", isDirectory: false))
        XCTAssertFalse(matcher.isExcluded(path: "/private/var/folders/demo/secret2/doc.pdf", name: "doc.pdf", isDirectory: false))
    }

    func testComponentFolderAndSubpathRules() {
        let rules = ExclusionRules(
            excludedFolders: ["node_modules", ".git", "build", ".build/debug", "  "]
        )
        let matcher = ExclusionMatcher(rules: rules)

        // Single-component directories exclude themselves and descendants
        XCTAssertTrue(matcher.isExcluded(path: "/proj/node_modules", name: "node_modules", isDirectory: true))
        XCTAssertTrue(matcher.isExcluded(path: "/proj/node_modules/pkg/index.js", name: "index.js", isDirectory: false))
        XCTAssertTrue(matcher.isExcluded(path: "/proj/.GIT/HEAD", name: "HEAD", isDirectory: false))

        // Regular file literally named "build" is NOT excluded by folder rule "build"
        XCTAssertTrue(matcher.isExcluded(path: "/proj/build", name: "build", isDirectory: true))
        XCTAssertFalse(matcher.isExcluded(path: "/proj/build", name: "build", isDirectory: false))
        XCTAssertTrue(matcher.isExcluded(path: "/proj/build/out.o", name: "out.o", isDirectory: false))

        // Relative subpath rule ".build/debug"
        XCTAssertTrue(matcher.isExcluded(path: "/proj/.build/debug", name: "debug", isDirectory: true))
        XCTAssertTrue(matcher.isExcluded(path: "/proj/.build/debug/App", name: "App", isDirectory: false))
        XCTAssertFalse(matcher.isExcluded(path: "/proj/debug", name: "debug", isDirectory: true))
    }

    func testExcludedFilenamesExactAndGlob() {
        let rules = ExclusionRules(
            excludedFilenames: [".DS_Store", "Thumbs.db", "*.tmp", "temp_?.log", "report[1].*"]
        )
        let matcher = ExclusionMatcher(rules: rules)

        XCTAssertTrue(matcher.isExcluded(path: "/a/.ds_store", name: ".ds_store", isDirectory: false))
        XCTAssertTrue(matcher.isExcluded(path: "/a/THUMBS.DB", name: "THUMBS.DB", isDirectory: false))
        XCTAssertTrue(matcher.isExcluded(path: "/a/cache.TMP", name: "cache.TMP", isDirectory: false))
        XCTAssertTrue(matcher.isExcluded(path: "/a/temp_1.log", name: "temp_1.log", isDirectory: false))
        XCTAssertFalse(matcher.isExcluded(path: "/a/temp_12.log", name: "temp_12.log", isDirectory: false))
        XCTAssertTrue(matcher.isExcluded(path: "/a/report[1].pdf", name: "report[1].pdf", isDirectory: false))
        XCTAssertFalse(matcher.isExcluded(path: "/a/report2.pdf", name: "report2.pdf", isDirectory: false))
        // Directory with matching filename pattern is not excluded by excludedFilenames
        XCTAssertFalse(matcher.isExcluded(path: "/a/cache.tmp", name: "cache.tmp", isDirectory: true))
    }

    func testExcludedKeywordsWithRelativeRootScoping() {
        let rules = ExclusionRules(
            excludedKeywords: ["folders", "secret", "  "]
        )
        let matcher = ExclusionMatcher(rules: rules)

        // When scoped to /var/folders/xyz/MyRoot, "/private/var/folders/xyz/MyRoot/keep.txt"
        // must NOT match ancestor "folders"
        XCTAssertFalse(
            matcher.isExcluded(
                path: "/private/var/folders/xyz/MyRoot/keep.txt",
                name: "keep.txt",
                isDirectory: false,
                relativeTo: "/var/folders/xyz/MyRoot"
            )
        )

        // Inside root, relative subpath "secret_docs/plan.md" DOES match "secret"
        XCTAssertTrue(
            matcher.isExcluded(
                path: "/private/var/folders/xyz/MyRoot/secret_docs/plan.md",
                name: "plan.md",
                isDirectory: false,
                relativeTo: "/var/folders/xyz/MyRoot"
            )
        )

        // Unscoped call checks full path
        XCTAssertTrue(
            matcher.isExcluded(
                path: "/private/var/folders/xyz/MyRoot/keep.txt",
                name: "keep.txt",
                isDirectory: false,
                relativeTo: nil
            )
        )
    }

    func testIsHiddenItemSemantics() {
        XCTAssertTrue(ExclusionMatcher.isHiddenItem(name: ".env", resourceIsHidden: false))
        XCTAssertFalse(ExclusionMatcher.isHiddenItem(name: ".", resourceIsHidden: false))
        XCTAssertFalse(ExclusionMatcher.isHiddenItem(name: "..", resourceIsHidden: false))
        XCTAssertTrue(ExclusionMatcher.isHiddenItem(name: "visible.txt", resourceIsHidden: true))
        XCTAssertTrue(ExclusionMatcher.isHiddenItem(name: "inner.txt", resourceIsHidden: false, parentIsHidden: true))
        XCTAssertFalse(ExclusionMatcher.isHiddenItem(name: "normal.txt", resourceIsHidden: false, parentIsHidden: false))
    }

    func testAbsoluteFolderRuleDoesNotExcludeRegularFileAtExactPathAndNFDNormalization() {
        let folderMatcher = ExclusionMatcher(rules: ExclusionRules(excludedFolders: ["/foo/bar"]))
        XCTAssertTrue(folderMatcher.isExcluded(path: "/foo/bar", name: "bar", isDirectory: true))
        XCTAssertTrue(folderMatcher.isExcluded(path: "/foo/bar/sub.txt", name: "sub.txt", isDirectory: false))
        XCTAssertFalse(folderMatcher.isExcluded(path: "/foo/bar", name: "bar", isDirectory: false))

        let nfdMatcher = ExclusionMatcher(
            rules: ExclusionRules(
                excludedFolders: ["cafe\u{0301}_dir", "/root/cafe\u{0301}_abs"],
                excludedFilenames: ["re\u{0301}sume\u{0301}.pdf"],
                excludedKeywords: ["na\u{00EF}ve"]
            )
        )
        XCTAssertTrue(nfdMatcher.isExcluded(path: "/root/caf\u{00E9}_dir/a.txt", name: "a.txt", isDirectory: false))
        XCTAssertTrue(nfdMatcher.isExcluded(path: "/root/caf\u{00E9}_abs/b.txt", name: "b.txt", isDirectory: false))
        XCTAssertFalse(nfdMatcher.isExcluded(path: "/root/caf\u{00E9}_abs", name: "caf\u{00E9}_abs", isDirectory: false))
        XCTAssertTrue(nfdMatcher.isExcluded(path: "/root/r\u{00E9}sum\u{00E9}.pdf", name: "r\u{00E9}sum\u{00E9}.pdf", isDirectory: false))
        XCTAssertTrue(nfdMatcher.isExcluded(path: "/root/nai\u{0308}ve_notes.txt", name: "nai\u{0308}ve_notes.txt", isDirectory: false))
    }
}
