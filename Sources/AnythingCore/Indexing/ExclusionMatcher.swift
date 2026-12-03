import Darwin
import Foundation

public struct ExclusionMatcher: Sendable, Equatable {
    public let rules: ExclusionRules

    private let excludedAbsoluteFolderPathsLower: [String]
    private let excludedRelativeSubpathsLower: [String]
    private let excludedFolderComponentsLower: Set<String>
    private let exactFilenamesLower: Set<String>
    private let globFilenamesLower: [String]
    private let keywordsLower: [String]

    public init(rules: ExclusionRules) {
        self.rules = rules

        var absSet: Set<String> = []
        var absList: [String] = []
        var relSubpaths: [String] = []
        var components: Set<String> = []

        for rawFolder in rules.excludedFolders {
            let trimmed = rawFolder.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
                let normalized = IndexedFolder.normalizePath(trimmed)
                for variant in Self.pathVariants(for: normalized) {
                    let lower = StringNormalization.precomposedLower(variant)
                    if absSet.insert(lower).inserted {
                        absList.append(lower)
                    }
                }
            } else {
                let stripped = StringNormalization.precomposedLower(Self.trimSlashes(trimmed))
                guard !stripped.isEmpty else { continue }
                if stripped.contains("/") {
                    relSubpaths.append(stripped)
                } else {
                    components.insert(stripped)
                }
            }
        }

        var exactNames: Set<String> = []
        var globNames: [String] = []
        for rawFilename in rules.excludedFilenames {
            let trimmed = rawFilename.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = StringNormalization.precomposedLower(trimmed)
            if lower.contains("*") || lower.contains("?") {
                globNames.append(lower)
            } else {
                exactNames.insert(lower)
            }
        }

        var keywords: [String] = []
        for rawKeyword in rules.excludedKeywords {
            let trimmed = rawKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            keywords.append(StringNormalization.precomposedLower(trimmed))
        }

        self.excludedAbsoluteFolderPathsLower = absList
        self.excludedRelativeSubpathsLower = relSubpaths
        self.excludedFolderComponentsLower = components
        self.exactFilenamesLower = exactNames
        self.globFilenamesLower = globNames
        self.keywordsLower = keywords
    }

    public func isExcluded(
        path: String,
        name: String,
        isDirectory: Bool,
        relativeTo rootPath: String? = nil
    ) -> Bool {
        let standardizedPath = URL(fileURLWithPath: path).standardized.path
        let normalizedPathLower = StringNormalization.precomposedLower(standardizedPath)
        let nameLower = StringNormalization.precomposedLower(name)

        let canonicalPathLower: String? = excludedAbsoluteFolderPathsLower.isEmpty
            ? nil
            : StringNormalization.precomposedLower(Self.canonicalPath(standardizedPath))

        let relativePathLower: String?
        if let rootPath {
            let trimmedRoot = rootPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedRoot.isEmpty {
                relativePathLower = nil
            } else {
                let normalizedRoot = IndexedFolder.normalizePath(trimmedRoot)
                let rootVariantsLower = Self.pathVariants(for: normalizedRoot).map { StringNormalization.precomposedLower($0) }
                let pathVariantsLower = Self.pathVariants(for: standardizedPath).map { StringNormalization.precomposedLower($0) }
                relativePathLower = Self.extractRelativePath(
                    pathVariantsLower: pathVariantsLower,
                    rootVariantsLower: rootVariantsLower
                )
            }
        } else {
            relativePathLower = nil
        }

        return isExcludedPrecomputed(
            normalizedPathLower: normalizedPathLower,
            canonicalPathLower: canonicalPathLower,
            nameLower: nameLower,
            isDirectory: isDirectory,
            relativePathLower: relativePathLower
        )
    }

    func isExcludedPrecomputed(
        normalizedPathLower: String,
        canonicalPathLower: String?,
        nameLower: String,
        isDirectory: Bool,
        relativePathLower: String?
    ) -> Bool {
        // 1. Absolute excluded folder prefixes (e.g. /foo/bar excludes /foo/bar dir and /foo/bar/x, not /foo/bar regular file or /foo/bar2)
        if !excludedAbsoluteFolderPathsLower.isEmpty {
            for rule in excludedAbsoluteFolderPathsLower {
                if Self.matchesFolderPrefix(pathLower: normalizedPathLower, ruleLower: rule, isDirectory: isDirectory) {
                    return true
                }
                if let canonicalPathLower,
                   canonicalPathLower != normalizedPathLower,
                   Self.matchesFolderPrefix(pathLower: canonicalPathLower, ruleLower: rule, isDirectory: isDirectory) {
                    return true
                }
            }
        }

        let scopePathLower = relativePathLower ?? normalizedPathLower

        // 2. Single-component and relative subpath folder rules
        if !excludedFolderComponentsLower.isEmpty || !excludedRelativeSubpathsLower.isEmpty {
            let folderScopePath: String
            if isDirectory {
                folderScopePath = scopePathLower
            } else {
                folderScopePath = Self.parentPath(of: scopePathLower)
            }

            if !folderScopePath.isEmpty {
                if !excludedFolderComponentsLower.isEmpty {
                    for component in folderScopePath.split(separator: "/") {
                        if excludedFolderComponentsLower.contains(String(component)) {
                            return true
                        }
                    }
                }

                if !excludedRelativeSubpathsLower.isEmpty {
                    for subpath in excludedRelativeSubpathsLower {
                        if folderScopePath == subpath
                            || folderScopePath.hasPrefix(subpath + "/")
                            || folderScopePath.hasSuffix("/" + subpath)
                            || folderScopePath.contains("/" + subpath + "/") {
                            return true
                        }
                    }
                }
            }
        }

        // 3. Excluded filenames (exact + pure-Swift glob; files only)
        if !isDirectory {
            if exactFilenamesLower.contains(nameLower) {
                return true
            }
            for pattern in globFilenamesLower where Self.globMatch(pattern: pattern, text: nameLower) {
                return true
            }
        }

        // 4. Excluded keywords (filename or relative path when scoped)
        if !keywordsLower.isEmpty {
            for keyword in keywordsLower {
                if nameLower.contains(keyword) || scopePathLower.contains(keyword) {
                    return true
                }
            }
        }

        return false
    }

    public static func isHiddenItem(
        name: String,
        resourceIsHidden: Bool,
        parentIsHidden: Bool = false
    ) -> Bool {
        parentIsHidden
            || resourceIsHidden
            || (name.hasPrefix(".") && name != "." && name != "..")
    }

    // MARK: - Helpers

    private static func trimSlashes(_ input: String) -> String {
        var result = input
        while result.hasPrefix("/") { result.removeFirst() }
        while result.hasSuffix("/") { result.removeLast() }
        return result
    }

    @inline(__always)
    private static func matchesFolderPrefix(pathLower: String, ruleLower: String, isDirectory: Bool) -> Bool {
        if ruleLower == "/" { return true }
        if pathLower.hasPrefix(ruleLower + "/") { return true }
        return isDirectory && pathLower == ruleLower
    }

    static func canonicalPath(_ path: String) -> String {
        if let cResolved = Darwin.realpath(path, nil) {
            defer { free(cResolved) }
            return URL(fileURLWithPath: String(cString: cResolved)).standardized.path
        }
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardized.path
        for prefix in ["/var", "/tmp", "/etc"] {
            if resolved == prefix || resolved.hasPrefix(prefix + "/") {
                return "/private" + resolved
            }
        }
        return resolved
    }

    static func pathVariants(for path: String) -> [String] {
        let standardized = URL(fileURLWithPath: path).standardized.path
        var seen: Set<String> = []
        var variants: [String] = []

        func appendUnique(_ candidate: String) {
            if seen.insert(candidate).inserted {
                variants.append(candidate)
            }
        }

        appendUnique(standardized)
        let resolved = URL(fileURLWithPath: standardized).resolvingSymlinksInPath().standardized.path
        appendUnique(resolved)
        appendUnique(canonicalPath(standardized))

        for base in [standardized, resolved] {
            for prefix in ["/var", "/tmp", "/etc"] {
                if base == prefix || base.hasPrefix(prefix + "/") {
                    appendUnique("/private" + base)
                }
                let privatePrefix = "/private" + prefix
                if base == privatePrefix || base.hasPrefix(privatePrefix + "/") {
                    appendUnique(String(base.dropFirst("/private".count)))
                }
            }
        }

        return variants
    }

    private static func extractRelativePath(
        pathVariantsLower: [String],
        rootVariantsLower: [String]
    ) -> String? {
        for pathLower in pathVariantsLower {
            for rootLower in rootVariantsLower {
                if pathLower == rootLower {
                    return ""
                }
                if rootLower == "/" {
                    return String(pathLower.dropFirst())
                }
                if pathLower.hasPrefix(rootLower + "/") {
                    return String(pathLower.dropFirst(rootLower.count + 1))
                }
            }
        }
        return nil
    }

    private static func parentPath(of path: String) -> String {
        guard let slashIndex = path.lastIndex(of: "/") else {
            return ""
        }
        if slashIndex == path.startIndex {
            return ""
        }
        return String(path[..<slashIndex])
    }

    static func globMatch(pattern: String, text: String) -> Bool {
        let p = Array(pattern)
        let t = Array(text)
        var pIdx = 0
        var tIdx = 0
        var starIdx: Int?
        var matchIdx = 0

        while tIdx < t.count {
            if pIdx < p.count && (p[pIdx] == "?" || p[pIdx] == t[tIdx]) {
                pIdx += 1
                tIdx += 1
            } else if pIdx < p.count && p[pIdx] == "*" {
                starIdx = pIdx
                matchIdx = tIdx
                pIdx += 1
            } else if let sIdx = starIdx {
                pIdx = sIdx + 1
                matchIdx += 1
                tIdx = matchIdx
            } else {
                return false
            }
        }

        while pIdx < p.count && p[pIdx] == "*" {
            pIdx += 1
        }
        return pIdx == p.count
    }
}
