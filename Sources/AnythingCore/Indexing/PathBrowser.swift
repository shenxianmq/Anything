import Darwin
import Foundation

public struct PathBrowseResponse: Sendable, Equatable {
    public let targetDirectory: String
    public let filterTerm: String
    public let directoryExists: Bool
    public let totalVisibleEntries: Int
    public let results: [SearchResult]

    public init(
        targetDirectory: String,
        filterTerm: String,
        directoryExists: Bool,
        totalVisibleEntries: Int,
        results: [SearchResult]
    ) {
        self.targetDirectory = targetDirectory
        self.filterTerm = filterTerm
        self.directoryExists = directoryExists
        self.totalVisibleEntries = totalVisibleEntries
        self.results = results
    }
}

public enum PathBrowser: Sendable {
    private static let datalessFlag: UInt32 = UInt32(bitPattern: SF_DATALESS)
    private static let hiddenFlag: UInt32 = UInt32(UF_HIDDEN)
    private static let dotByte: UInt8 = UInt8(ascii: ".")

    private struct ResolvedTarget {
        let targetDirectory: String
        let filterTerm: String
        let directoryExists: Bool
    }

    public static func isPathQuery(_ rawText: String) -> Bool {
        let normalized = normalizeRawQuery(rawText)
        return normalized.hasPrefix("/") || normalized.hasPrefix("~")
    }

    public static func browse(
        query: SearchQuery,
        frecencyBonuses: [String: Double] = [:]
    ) -> PathBrowseResponse {
        let normalized = normalizeRawQuery(query.rawText)
        guard normalized.hasPrefix("/") || normalized.hasPrefix("~") else {
            return PathBrowseResponse(
                targetDirectory: "",
                filterTerm: "",
                directoryExists: false,
                totalVisibleEntries: 0,
                results: []
            )
        }

        let resolved = resolvePathWithSpaceFallback(normalized)
        guard resolved.directoryExists else {
            return PathBrowseResponse(
                targetDirectory: resolved.targetDirectory,
                filterTerm: resolved.filterTerm,
                directoryExists: false,
                totalVisibleEntries: 0,
                results: []
            )
        }

        guard let dir = opendir(resolved.targetDirectory) else {
            return PathBrowseResponse(
                targetDirectory: resolved.targetDirectory,
                filterTerm: resolved.filterTerm,
                directoryExists: true,
                totalVisibleEntries: 0,
                results: []
            )
        }
        defer { closedir(dir) }

        let allowedExtensions = Set(
            query.extensionFilters
                .map { StringNormalization.normalizeExtension($0) }
                .filter { !$0.isEmpty }
        )
        let hasExtFilter = !allowedExtensions.isEmpty
        let parentPrefix = resolved.targetDirectory == "/" ? "/" : (resolved.targetDirectory + "/")

        var visibleEntries: [FileEntry] = []
        var pinyinCache: [String: PinyinConversionResult] = [:]

        while let entryPtr = readdir(dir) {
            let nameLength = Int(entryPtr.pointee.d_namlen)
            guard nameLength > 0 else { continue }

            let name: String = withUnsafePointer(to: entryPtr.pointee.d_name) { namePtr in
                namePtr.withMemoryRebound(to: UInt8.self, capacity: nameLength) { bytesPtr in
                    if nameLength == 1 && bytesPtr[0] == dotByte {
                        return ""
                    }
                    if nameLength == 2
                        && bytesPtr[0] == dotByte
                        && bytesPtr[1] == dotByte {
                        return ""
                    }
                    return String(
                        decoding: UnsafeBufferPointer(start: bytesPtr, count: nameLength),
                        as: UTF8.self
                    )
                }
            }
            guard !name.isEmpty else { continue }

            let fullPath = parentPrefix + name
            var linkStat = stat()
            guard lstat(fullPath, &linkStat) == 0 else { continue }

            let fileType = linkStat.st_mode & S_IFMT
            let isSymbolicLink = (fileType == S_IFLNK)
            let stFlags = linkStat.st_flags
            let isDataless = (stFlags & datalessFlag) != 0
            let isFlagHidden = (stFlags & hiddenFlag) != 0
            let isDotHidden = name.hasPrefix(".")
            let isHidden = isDotHidden || isFlagHidden

            if !query.includeHidden {
                if resolved.filterTerm.hasPrefix(".") {
                    // Show all direct children when user explicitly types a leading dot (e.g. ~/. or ~/.gem).
                } else if !resolved.filterTerm.isEmpty {
                    if isDotHidden {
                        continue
                    }
                } else {
                    if isHidden {
                        continue
                    }
                }
            }

            let isDirectory: Bool
            let effectiveStat: stat
            if isSymbolicLink {
                var targetStat = stat()
                if stat(fullPath, &targetStat) == 0 {
                    isDirectory = (targetStat.st_mode & S_IFMT) == S_IFDIR
                    effectiveStat = targetStat
                } else {
                    isDirectory = false
                    effectiveStat = linkStat
                }
            } else {
                isDirectory = (fileType == S_IFDIR)
                effectiveStat = linkStat
            }

            guard query.kindFilter.matches(isDirectory: isDirectory) else { continue }

            let nameLower = StringNormalization.precomposedLower(name)
            let extLower = isDirectory ? "" : DirectoryScanner.pathExtensionLower(from: nameLower)
            if hasExtFilter && !allowedExtensions.contains(extLower) {
                continue
            }

            let size: UInt64 = isDirectory ? 0 : (effectiveStat.st_size > 0 ? UInt64(effectiveStat.st_size) : 0)
            let modifiedAt = TimeInterval(effectiveStat.st_mtimespec.tv_sec)
                + TimeInterval(effectiveStat.st_mtimespec.tv_nsec) / 1_000_000_000.0

            let pinyinInitials: String
            let pinyinFull: String
            if StringNormalization.isPureASCII(name) {
                pinyinInitials = ""
                pinyinFull = ""
            } else if let cached = pinyinCache[name] {
                pinyinInitials = cached.initials
                pinyinFull = cached.full
            } else {
                let computed = PinyinConverter.shared.convert(name)
                pinyinCache[name] = computed
                pinyinInitials = computed.initials
                pinyinFull = computed.full
            }

            let entry = FileEntry(
                normalizedPath: fullPath,
                name: name,
                nameLower: nameLower,
                extLower: extLower,
                pinyinInitials: pinyinInitials,
                pinyinFull: pinyinFull,
                isDirectory: isDirectory,
                isHidden: isHidden,
                size: size,
                modifiedAt: modifiedAt,
                isDataless: isDataless,
                relativePathLower: nameLower
            )
            visibleEntries.append(entry)
        }

        let totalVisibleEntries = visibleEntries.count
        let maxResults = max(0, query.maxResults)

        guard maxResults > 0, !visibleEntries.isEmpty else {
            return PathBrowseResponse(
                targetDirectory: resolved.targetDirectory,
                filterTerm: resolved.filterTerm,
                directoryExists: true,
                totalVisibleEntries: totalVisibleEntries,
                results: []
            )
        }

        let results: [SearchResult]
        if resolved.filterTerm.isEmpty || resolved.filterTerm == "." {
            let candidates = resolved.filterTerm == "."
                ? visibleEntries.filter { $0.name.hasPrefix(".") }
                : visibleEntries
            let matchKind: MatchKind = resolved.filterTerm == "." ? .prefixName : .pathMatch
            var mapped = candidates.map { entry in
                let bonus = frecencyBonuses[entry.path] ?? 0.0
                return SearchResult(
                    entry: entry,
                    score: 100.0 + bonus,
                    matchedSnippet: nil,
                    matchKind: matchKind
                )
            }
            mapped.sort { lhs, rhs in
                compareUnfilteredResults(
                    lhs,
                    rhs,
                    sortMode: query.sortMode,
                    foldersOnTop: query.foldersOnTop
                )
            }
            results = Array(mapped.prefix(maxResults))
        } else {
            let subQuery = SearchQuery(
                rawText: resolved.filterTerm,
                extensionFilters: query.extensionFilters,
                includeHidden: true,
                searchContent: false,
                maxResults: maxResults,
                kindFilter: query.kindFilter,
                sortMode: query.sortMode,
                foldersOnTop: query.foldersOnTop
            )
            results = SearchScorer().score(
                entries: visibleEntries,
                query: subQuery,
                frecencyBonuses: frecencyBonuses
            )
        }

        return PathBrowseResponse(
            targetDirectory: resolved.targetDirectory,
            filterTerm: resolved.filterTerm,
            directoryExists: true,
            totalVisibleEntries: totalVisibleEntries,
            results: results
        )
    }

    public static func completionText(for entry: FileEntry, originalQuery: String) -> String {
        let normalizedQuery = normalizeRawQuery(originalQuery)
        var completedPath = entry.path

        if normalizedQuery.hasPrefix("~") {
            let homeDir = URL(fileURLWithPath: NSHomeDirectory()).standardized.path
            let homePrefix = homeDir == "/" ? "/" : (homeDir + "/")
            if completedPath == homeDir {
                completedPath = "~"
            } else if completedPath.hasPrefix(homePrefix) {
                completedPath = "~/" + String(completedPath.dropFirst(homePrefix.count))
            }
        }

        if entry.isDirectory && !completedPath.hasSuffix("/") {
            completedPath += "/"
        }
        return completedPath
    }

    // MARK: - Private Helpers

    private static func normalizeRawQuery(_ rawText: String) -> String {
        var trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2,
           (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"")) ||
           (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")) {
            trimmed = String(trimmed.dropFirst().dropLast())
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    private static func resolvePathWithSpaceFallback(_ normalized: String) -> ResolvedTarget {
        let primary = resolvePath(normalized)
        if primary.directoryExists {
            return primary
        }
        if normalized.contains("\\ ") {
            let unescaped = normalized.replacingOccurrences(of: "\\ ", with: " ")
            let fallback = resolvePath(unescaped)
            if fallback.directoryExists {
                return fallback
            }
        }
        return primary
    }

    private static func resolvePath(_ candidate: String) -> ResolvedTarget {
        let hasTrailingSlash = candidate.hasSuffix("/")
        let expanded = (candidate as NSString).expandingTildeInPath

        guard expanded.hasPrefix("/") else {
            return ResolvedTarget(
                targetDirectory: candidate,
                filterTerm: "",
                directoryExists: false
            )
        }

        // Preserve trailing `/.` (e.g. `~/.` or `/etc/.`) so hidden entries can be matched immediately.
        if !hasTrailingSlash && (expanded == "/." || expanded.hasSuffix("/.")) {
            let parent = URL(fileURLWithPath: expanded)
                .deletingLastPathComponent()
                .standardized
                .path
            return ResolvedTarget(
                targetDirectory: parent,
                filterTerm: ".",
                directoryExists: isExistingDirectory(parent)
            )
        }

        let standardizedPath = URL(fileURLWithPath: expanded).standardized.path

        if hasTrailingSlash {
            return ResolvedTarget(
                targetDirectory: standardizedPath,
                filterTerm: "",
                directoryExists: isExistingDirectory(standardizedPath)
            )
        }

        if isExistingDirectory(standardizedPath) {
            return ResolvedTarget(
                targetDirectory: standardizedPath,
                filterTerm: "",
                directoryExists: true
            )
        }

        let url = URL(fileURLWithPath: standardizedPath)
        let parentDirectory = url.deletingLastPathComponent().standardized.path
        let lastComponent = url.lastPathComponent
        return ResolvedTarget(
            targetDirectory: parentDirectory,
            filterTerm: lastComponent,
            directoryExists: isExistingDirectory(parentDirectory)
        )
    }

    private static func isExistingDirectory(_ path: String) -> Bool {
        var st = stat()
        guard stat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    private static func compareUnfilteredResults(
        _ lhs: SearchResult,
        _ rhs: SearchResult,
        sortMode: SearchSortMode,
        foldersOnTop: Bool
    ) -> Bool {
        let lhsEntry = lhs.entry
        let rhsEntry = rhs.entry

        if foldersOnTop && lhsEntry.isDirectory != rhsEntry.isDirectory {
            return lhsEntry.isDirectory
        }

        switch sortMode {
        case .relevance:
            break
        case .modifiedDate:
            if lhsEntry.modifiedAt != rhsEntry.modifiedAt {
                return lhsEntry.modifiedAt > rhsEntry.modifiedAt
            }
        case .fileSize:
            if !foldersOnTop && lhsEntry.isDirectory != rhsEntry.isDirectory {
                return !lhsEntry.isDirectory
            }
            if lhsEntry.size != rhsEntry.size {
                return lhsEntry.size > rhsEntry.size
            }
        }

        let nameOrder = lhsEntry.name.localizedStandardCompare(rhsEntry.name)
        if nameOrder != .orderedSame {
            return nameOrder == .orderedAscending
        }
        return lhsEntry.path < rhsEntry.path
    }
}
