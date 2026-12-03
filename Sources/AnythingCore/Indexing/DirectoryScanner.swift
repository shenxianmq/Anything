import Darwin
import Foundation

public struct DirectoryScanner: Sendable {
    public typealias POSIXFlagsProvider = @Sendable (_ path: String) -> UInt32?

    private static let datalessFlag: UInt32 = UInt32(bitPattern: SF_DATALESS)
    private static let hiddenFlag: UInt32 = UInt32(UF_HIDDEN)
    private static let dotByte: UInt8 = UInt8(ascii: ".")

    private struct TraversalFrame {
        let dirPath: String
        let relativeDirPath: String
        let dirPathLower: String
        let relativeDirPathLower: String
        let isHidden: Bool
    }

    private struct CompactTraversalFrame {
        let dirPath: String
        let relativeDirPath: String
        let dirPathLower: String
        let relativeDirPathLower: String
        let dirID: UInt32
        let isHidden: Bool
    }

    private let flagsProvider: POSIXFlagsProvider?

    public init() {
        self.flagsProvider = nil
    }

    init(flagsProvider: POSIXFlagsProvider?) {
        self.flagsProvider = flagsProvider
    }

    public func scanFolder(
        _ folderPath: String,
        exclusions: ExclusionRules = ExclusionRules()
    ) -> [FileEntry] {
        let trimmed = folderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let normalizedRoot = IndexedFolder.normalizePath(trimmed)
        guard !normalizedRoot.isEmpty else { return [] }

        var rootStat = stat()
        guard stat(normalizedRoot, &rootStat) == 0,
              (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            return []
        }

        let canonicalRootPath = ExclusionMatcher.canonicalPath(normalizedRoot)
        let matcher = ExclusionMatcher(rules: exclusions)
        let rootPathLower = StringNormalization.precomposedLower(canonicalRootPath)

        var entries: [FileEntry] = []
        var localPinyinCache: [String: PinyinConversionResult] = [:]

        // Root itself starts with isHidden = false so hidden ancestors above root do not hide descendants.
        let rootFrame = TraversalFrame(
            dirPath: canonicalRootPath,
            relativeDirPath: "",
            dirPathLower: rootPathLower,
            relativeDirPathLower: "",
            isHidden: false
        )
        traverseIterativeDFS(
            initialFrame: rootFrame,
            matcher: matcher,
            pinyinCache: &localPinyinCache,
            into: &entries
        )

        return entries
    }

    /// Scans `folderPath` directly into a compact arena-backed `CompactFolderIndex`,
    /// interning each directory once per DFS frame and avoiding per-file `FileEntry` / `path` String storage.
    func scanFolderCompact(
        _ folderPath: String,
        exclusions: ExclusionRules = ExclusionRules()
    ) -> CompactFolderIndex {
        let trimmed = folderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return CompactFolderIndex.empty() }

        let normalizedRoot = IndexedFolder.normalizePath(trimmed)
        guard !normalizedRoot.isEmpty else { return CompactFolderIndex.empty() }

        var rootStat = stat()
        guard stat(normalizedRoot, &rootStat) == 0,
              (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            return CompactFolderIndex.empty()
        }

        let canonicalRootPath = ExclusionMatcher.canonicalPath(normalizedRoot)
        let basePrefix = canonicalRootPath == "/" ? "/" : (canonicalRootPath + "/")
        let hasExclusions = !exclusions.excludedFolders.isEmpty
            || !exclusions.excludedFilenames.isEmpty
            || !exclusions.excludedKeywords.isEmpty
        let matcher = ExclusionMatcher(rules: exclusions)
        let rootPathLower = StringNormalization.precomposedLower(canonicalRootPath)

        var builder = CompactFolderIndex.Builder(basePrefix: basePrefix)
        var localPinyinCache: [String: PinyinConversionResult] = [:]

        let rootFrame = CompactTraversalFrame(
            dirPath: canonicalRootPath,
            relativeDirPath: "",
            dirPathLower: rootPathLower,
            relativeDirPathLower: "",
            dirID: 0,
            isHidden: false
        )
        traverseIterativeDFSCompact(
            initialFrame: rootFrame,
            hasExclusions: hasExclusions,
            matcher: matcher,
            pinyinCache: &localPinyinCache,
            into: &builder
        )

        return CompactFolderIndex(base: builder.build())
    }

    // MARK: - Incremental Scanning Helpers

    func isAncestorHidden(of fullPath: String, underCanonicalRoot canonicalRootPath: String) -> Bool {
        guard let relPath = Self.strictRelativePath(fullPath, underCanonicalRoot: canonicalRootPath),
              !relPath.isEmpty else {
            return false
        }

        let components = relPath.split(separator: "/")
        guard components.count > 1 else {
            return false
        }

        var currentPath = canonicalRootPath
        for idx in 0..<(components.count - 1) {
            let component = String(components[idx])
            if currentPath == "/" {
                currentPath = "/" + component
            } else {
                currentPath += "/" + component
            }

            if component.hasPrefix(".") && component != "." && component != ".." {
                return true
            }

            let stFlags: UInt32
            if let overrideFlags = flagsProvider?(currentPath) {
                stFlags = overrideFlags
            } else {
                var st = stat()
                if lstat(currentPath, &st) == 0 {
                    stFlags = st.st_flags
                } else {
                    stFlags = 0
                }
            }
            if (stFlags & Self.hiddenFlag) != 0 {
                return true
            }
        }

        return false
    }

    func scanSingleEntry(
        at fullPath: String,
        underCanonicalRoot canonicalRootPath: String,
        exclusions matcher: ExclusionMatcher,
        parentIsHidden: Bool
    ) -> FileEntry? {
        var cache: [String: PinyinConversionResult] = [:]
        return scanSingleEntry(
            at: fullPath,
            underCanonicalRoot: canonicalRootPath,
            exclusions: matcher,
            parentIsHidden: parentIsHidden,
            pinyinCache: &cache
        )
    }

    func scanSingleEntry(
        at fullPath: String,
        underCanonicalRoot canonicalRootPath: String,
        exclusions matcher: ExclusionMatcher,
        parentIsHidden: Bool,
        pinyinCache: inout [String: PinyinConversionResult]
    ) -> FileEntry? {
        autoreleasepool {
            guard let relativePath = Self.strictRelativePath(fullPath, underCanonicalRoot: canonicalRootPath),
                  !relativePath.isEmpty else {
                return nil
            }

            var st = stat()
            guard lstat(fullPath, &st) == 0 else { return nil }

            let name: String
            if let lastSlash = relativePath.lastIndex(of: "/") {
                name = String(relativePath[relativePath.index(after: lastSlash)...])
            } else {
                name = relativePath
            }
            guard !name.isEmpty else { return nil }

            let nameLower = StringNormalization.precomposedLower(name)
            let pathLower = StringNormalization.precomposedLower(fullPath)
            let relativePathLower = StringNormalization.precomposedLower(relativePath)

            return buildEntryIfIncluded(
                fullPath: fullPath,
                name: name,
                nameLower: nameLower,
                pathLower: pathLower,
                relativePathLower: relativePathLower,
                st: st,
                parentIsHidden: parentIsHidden,
                matcher: matcher,
                pinyinCache: &pinyinCache
            )
        }
    }

    func scanSubtree(
        at dirPath: String,
        underCanonicalRoot canonicalRootPath: String,
        exclusions matcher: ExclusionMatcher,
        parentIsHidden: Bool
    ) -> [FileEntry] {
        var cache: [String: PinyinConversionResult] = [:]
        return scanSubtree(
            at: dirPath,
            underCanonicalRoot: canonicalRootPath,
            exclusions: matcher,
            parentIsHidden: parentIsHidden,
            pinyinCache: &cache
        )
    }

    func scanSubtree(
        at dirPath: String,
        underCanonicalRoot canonicalRootPath: String,
        exclusions matcher: ExclusionMatcher,
        parentIsHidden: Bool,
        pinyinCache: inout [String: PinyinConversionResult]
    ) -> [FileEntry] {
        guard !Task.isCancelled else { return [] }
        guard let relativePath = Self.strictRelativePath(dirPath, underCanonicalRoot: canonicalRootPath),
              !relativePath.isEmpty else {
            return []
        }

        guard let rootEntry = scanSingleEntry(
            at: dirPath,
            underCanonicalRoot: canonicalRootPath,
            exclusions: matcher,
            parentIsHidden: parentIsHidden,
            pinyinCache: &pinyinCache
        ) else {
            return []
        }

        var entries: [FileEntry] = [rootEntry]
        guard rootEntry.isDirectory else {
            return entries
        }

        let startFrame = TraversalFrame(
            dirPath: dirPath,
            relativeDirPath: relativePath,
            dirPathLower: rootEntry.pathLower,
            relativeDirPathLower: rootEntry.relativePathLower ?? StringNormalization.precomposedLower(relativePath),
            isHidden: rootEntry.isHidden
        )
        traverseIterativeDFS(
            initialFrame: startFrame,
            matcher: matcher,
            pinyinCache: &pinyinCache,
            into: &entries
        )

        return entries
    }

    // MARK: - Iterative POSIX DFS Core

    private func traverseIterativeDFS(
        initialFrame: TraversalFrame,
        matcher: ExclusionMatcher,
        pinyinCache: inout [String: PinyinConversionResult],
        into entries: inout [FileEntry]
    ) {
        var stack: [TraversalFrame] = [initialFrame]
        stack.reserveCapacity(64)

        while let frame = stack.popLast() {
            if Task.isCancelled { break }

            autoreleasepool {
                guard let dir = opendir(frame.dirPath) else {
                    return
                }
                defer { closedir(dir) }

                let parentIsSlash = (frame.dirPath == "/")
                let parentPrefix = parentIsSlash ? "/" : (frame.dirPath + "/")
                let parentPrefixLower = parentIsSlash ? "/" : (frame.dirPathLower + "/")
                let hasRelParent = !frame.relativeDirPath.isEmpty
                let relPrefix = hasRelParent ? (frame.relativeDirPath + "/") : ""
                let relPrefixLower = hasRelParent ? (frame.relativeDirPathLower + "/") : ""

                var pendingSubdirs: [TraversalFrame] = []
                var entryCounter = 0

                while let entryPtr = readdir(dir) {
                    entryCounter &+= 1
                    if (entryCounter & 0xFF) == 0, Task.isCancelled {
                        return
                    }

                    let nameLength = Int(entryPtr.pointee.d_namlen)
                    guard nameLength > 0 else { continue }

                    let name: String = withUnsafePointer(to: entryPtr.pointee.d_name) { namePtr in
                        namePtr.withMemoryRebound(to: UInt8.self, capacity: nameLength) { bytesPtr in
                            if nameLength == 1 && bytesPtr[0] == Self.dotByte {
                                return ""
                            }
                            if nameLength == 2
                                && bytesPtr[0] == Self.dotByte
                                && bytesPtr[1] == Self.dotByte {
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
                    var st = stat()
                    guard lstat(fullPath, &st) == 0 else { continue }

                    let relativePath = hasRelParent ? (relPrefix + name) : name
                    let nameLower = StringNormalization.precomposedLower(name)
                    let pathLower = parentPrefixLower + nameLower
                    let relativePathLower = hasRelParent ? (relPrefixLower + nameLower) : nameLower

                    guard let fileEntry = buildEntryIfIncluded(
                        fullPath: fullPath,
                        name: name,
                        nameLower: nameLower,
                        pathLower: pathLower,
                        relativePathLower: relativePathLower,
                        st: st,
                        parentIsHidden: frame.isHidden,
                        matcher: matcher,
                        pinyinCache: &pinyinCache
                    ) else {
                        continue
                    }

                    entries.append(fileEntry)

                    if fileEntry.isDirectory {
                        pendingSubdirs.append(
                            TraversalFrame(
                                dirPath: fullPath,
                                relativeDirPath: relativePath,
                                dirPathLower: pathLower,
                                relativeDirPathLower: relativePathLower,
                                isHidden: fileEntry.isHidden
                            )
                        )
                    }
                }

                // Push in reverse so stack pops in discovery order
                if !pendingSubdirs.isEmpty {
                    stack.append(contentsOf: pendingSubdirs.reversed())
                }
            }
        }
    }

    private func traverseIterativeDFSCompact(
        initialFrame: CompactTraversalFrame,
        hasExclusions: Bool,
        matcher: ExclusionMatcher,
        pinyinCache: inout [String: PinyinConversionResult],
        into builder: inout CompactFolderIndex.Builder
    ) {
        var stack: [CompactTraversalFrame] = [initialFrame]
        stack.reserveCapacity(64)

        var pathCBuffer: [CChar] = []
        pathCBuffer.reserveCapacity(1024)
        var lowerScratch: [UInt8] = []
        lowerScratch.reserveCapacity(256)
        let emptyBuf = UnsafeBufferPointer<UInt8>(start: nil, count: 0)

        while let frame = stack.popLast() {
            if Task.isCancelled { break }

            autoreleasepool {
                guard let dir = opendir(frame.dirPath) else {
                    return
                }
                defer { closedir(dir) }

                let parentIsSlash = (frame.dirPath == "/")
                let parentPrefix = parentIsSlash ? "/" : (frame.dirPath + "/")
                let parentPrefixLower = parentIsSlash ? "/" : (frame.dirPathLower + "/")
                let hasRelParent = !frame.relativeDirPath.isEmpty
                let relPrefix = hasRelParent ? (frame.relativeDirPath + "/") : ""
                let relPrefixLower = hasRelParent ? (frame.relativeDirPathLower + "/") : ""

                let parentPrefixByteCount = parentPrefix.utf8.count
                pathCBuffer.removeAll(keepingCapacity: true)
                for byte in parentPrefix.utf8 {
                    pathCBuffer.append(CChar(bitPattern: byte))
                }

                var pendingSubdirs: [CompactTraversalFrame] = []
                var entryCounter = 0

                while let entryPtr = readdir(dir) {
                    entryCounter &+= 1
                    if (entryCounter & 0xFF) == 0, Task.isCancelled {
                        return
                    }

                    let nameLength = Int(entryPtr.pointee.d_namlen)
                    guard nameLength > 0 else { continue }

                    withUnsafePointer(to: entryPtr.pointee.d_name) { namePtr in
                        namePtr.withMemoryRebound(to: UInt8.self, capacity: nameLength) { bytesPtr in
                            if nameLength == 1 && bytesPtr[0] == Self.dotByte {
                                return
                            }
                            if nameLength == 2
                                && bytesPtr[0] == Self.dotByte
                                && bytesPtr[1] == Self.dotByte {
                                return
                            }

                            let nameBytes = UnsafeBufferPointer(start: bytesPtr, count: nameLength)

                            // Reuse contiguous C-string buffer for lstat
                            pathCBuffer.removeSubrange(parentPrefixByteCount...)
                            if pathCBuffer.capacity < parentPrefixByteCount + nameLength + 1 {
                                pathCBuffer.reserveCapacity(parentPrefixByteCount + nameLength + 1)
                            }
                            for i in 0..<nameLength {
                                pathCBuffer.append(CChar(bitPattern: bytesPtr[i]))
                            }
                            pathCBuffer.append(0)

                            var st = stat()
                            let statResult = pathCBuffer.withUnsafeBufferPointer { cBuf -> Int32 in
                                guard let base = cBuf.baseAddress else { return -1 }
                                return lstat(base, &st)
                            }
                            guard statResult == 0 else { return }

                            let fileType = st.st_mode & S_IFMT
                            let isSymbolicLink = (fileType == S_IFLNK)
                            let isDirectory = (fileType == S_IFDIR) && !isSymbolicLink

                            let asciiClass = CompactFolderIndex.inspectASCII(nameBytes)

                            // Fast path: pure ASCII non-directory with no exclusions and no custom flagsProvider
                            if !isDirectory && !hasExclusions && flagsProvider == nil && asciiClass != .nonASCII {
                                let stFlags = st.st_flags
                                let isDataless = (stFlags & Self.datalessFlag) != 0
                                let resourceOrFlagHidden = (stFlags & Self.hiddenFlag) != 0
                                let effectiveHidden = frame.isHidden
                                    || resourceOrFlagHidden
                                    || bytesPtr[0] == Self.dotByte
                                let size: UInt64 = st.st_size > 0 ? UInt64(st.st_size) : 0
                                let modifiedAt = TimeInterval(st.st_mtimespec.tv_sec)
                                    + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0

                                let fastAppended: Bool
                                if asciiClass == .pureASCIILower {
                                    let extLen = UInt16(CompactFolderIndex.pathExtensionByteLength(from: nameBytes))
                                    fastAppended = builder.appendStandardKnownDir(
                                        parentDirID: frame.dirID,
                                        name: nameBytes,
                                        nameLower: nameBytes,
                                        nameLowerEqualsName: true,
                                        extLen: extLen,
                                        pinyinInitials: emptyBuf,
                                        pinyinFull: emptyBuf,
                                        isDirectory: false,
                                        isHidden: effectiveHidden,
                                        isDataless: isDataless,
                                        hasRelativePathLower: true,
                                        size: size,
                                        modifiedAt: modifiedAt,
                                        isNameASCII: true,
                                        isNameLowerASCII: true
                                    )
                                } else {
                                    CompactFolderIndex.lowercaseASCII(nameBytes, into: &lowerScratch)
                                    fastAppended = lowerScratch.withUnsafeBufferPointer { lowerBuf in
                                        let extLen = UInt16(CompactFolderIndex.pathExtensionByteLength(from: lowerBuf))
                                        return builder.appendStandardKnownDir(
                                            parentDirID: frame.dirID,
                                            name: nameBytes,
                                            nameLower: lowerBuf,
                                            nameLowerEqualsName: false,
                                            extLen: extLen,
                                            pinyinInitials: emptyBuf,
                                            pinyinFull: emptyBuf,
                                            isDirectory: false,
                                            isHidden: effectiveHidden,
                                            isDataless: isDataless,
                                            hasRelativePathLower: true,
                                            size: size,
                                            modifiedAt: modifiedAt,
                                            isNameASCII: true,
                                            isNameLowerASCII: true
                                        )
                                    }
                                }
                                if fastAppended {
                                    return
                                }
                                // Fall through to general path -> appendCustomOverride when arena bounds overflow
                            }

                            // General path (directories, non-ASCII, exclusions active, custom flagsProvider, or arena overflow)
                            var name = String(decoding: nameBytes, as: UTF8.self)
                            guard !name.isEmpty else { return }

                            var nameLower = StringNormalization.precomposedLower(name)
                            let fullPath = parentPrefix + name
                            let relativePathLower = hasRelParent ? (relPrefixLower + nameLower) : nameLower

                            if hasExclusions {
                                let pathLower = parentPrefixLower + nameLower
                                if matcher.isExcludedPrecomputed(
                                    normalizedPathLower: pathLower,
                                    canonicalPathLower: pathLower,
                                    nameLower: nameLower,
                                    isDirectory: isDirectory,
                                    relativePathLower: relativePathLower
                                ) {
                                    return
                                }
                            }

                            let stFlags = flagsProvider?(fullPath) ?? st.st_flags
                            let isDataless = (stFlags & Self.datalessFlag) != 0
                            let resourceOrFlagHidden = (stFlags & Self.hiddenFlag) != 0
                            let effectiveHidden = ExclusionMatcher.isHiddenItem(
                                name: name,
                                resourceIsHidden: resourceOrFlagHidden,
                                parentIsHidden: frame.isHidden
                            )

                            let size: UInt64 = isDirectory ? 0 : (st.st_size > 0 ? UInt64(st.st_size) : 0)
                            let modifiedAt = TimeInterval(st.st_mtimespec.tv_sec)
                                + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0

                            var pinyinInitials: String
                            var pinyinFull: String
                            if asciiClass != .nonASCII {
                                pinyinInitials = ""
                                pinyinFull = ""
                            } else if let cached = pinyinCache[name] {
                                pinyinInitials = cached.initials
                                pinyinFull = cached.full
                            } else {
                                let computed = PinyinConverter.shared.convert(name)
                                if pinyinCache.count > 10_000 {
                                    pinyinCache.removeAll(keepingCapacity: true)
                                }
                                pinyinCache[name] = computed
                                pinyinInitials = computed.initials
                                pinyinFull = computed.full
                            }

                            let appended: Bool = name.withUTF8 { nBuf in
                                nameLower.withUTF8 { nlBuf in
                                    pinyinInitials.withUTF8 { initBuf in
                                        pinyinFull.withUTF8 { fullBuf in
                                            let extLen: UInt16 = isDirectory
                                                ? 0
                                                : UInt16(CompactFolderIndex.pathExtensionByteLength(from: nlBuf))
                                            let sameLower = CompactFolderIndex.utf8Equals(nBuf, nlBuf)
                                            let isNameASCII = (asciiClass != .nonASCII)
                                            let isNameLowerASCII = isNameASCII ? true : CompactFolderIndex.isAllASCII(nlBuf)
                                            return builder.appendStandardKnownDir(
                                                parentDirID: frame.dirID,
                                                name: nBuf,
                                                nameLower: nlBuf,
                                                nameLowerEqualsName: sameLower,
                                                extLen: extLen,
                                                pinyinInitials: initBuf,
                                                pinyinFull: fullBuf,
                                                isDirectory: isDirectory,
                                                isHidden: effectiveHidden,
                                                isDataless: isDataless,
                                                hasRelativePathLower: true,
                                                size: size,
                                                modifiedAt: modifiedAt,
                                                isNameASCII: isNameASCII,
                                                isNameLowerASCII: isNameLowerASCII
                                            )
                                        }
                                    }
                                }
                            }

                            if !appended {
                                let extLower = isDirectory ? "" : Self.pathExtensionLower(from: nameLower)
                                builder.appendCustomOverride(
                                    FileEntry(
                                        normalizedPath: fullPath,
                                        name: name,
                                        nameLower: nameLower,
                                        extLower: extLower,
                                        pinyinInitials: pinyinInitials,
                                        pinyinFull: pinyinFull,
                                        isDirectory: isDirectory,
                                        isHidden: effectiveHidden,
                                        size: size,
                                        modifiedAt: modifiedAt,
                                        isDataless: isDataless,
                                        relativePathLower: relativePathLower
                                    )
                                )
                            }

                            if isDirectory {
                                let childRelPath = hasRelParent ? (relPrefix + name) : name
                                let childPathLower = parentPrefixLower + nameLower
                                if let childDirID = builder.internDirectory(raw: childRelPath, lower: relativePathLower) {
                                    pendingSubdirs.append(
                                        CompactTraversalFrame(
                                            dirPath: fullPath,
                                            relativeDirPath: childRelPath,
                                            dirPathLower: childPathLower,
                                            relativeDirPathLower: relativePathLower,
                                            dirID: childDirID,
                                            isHidden: effectiveHidden
                                        )
                                    )
                                } else {
                                    // Fallback when directory arena or UInt16 length overflows:
                                    // scan the child subtree via general DFS and preserve all entries as custom overrides.
                                    var fallbackEntries: [FileEntry] = []
                                    let fallbackFrame = TraversalFrame(
                                        dirPath: fullPath,
                                        relativeDirPath: childRelPath,
                                        dirPathLower: childPathLower,
                                        relativeDirPathLower: relativePathLower,
                                        isHidden: effectiveHidden
                                    )
                                    traverseIterativeDFS(
                                        initialFrame: fallbackFrame,
                                        matcher: matcher,
                                        pinyinCache: &pinyinCache,
                                        into: &fallbackEntries
                                    )
                                    for entry in fallbackEntries {
                                        builder.appendCustomOverride(entry)
                                    }
                                }
                            }
                        }
                    }
                }

                // Push in reverse so stack pops in discovery order
                if !pendingSubdirs.isEmpty {
                    stack.append(contentsOf: pendingSubdirs.reversed())
                }
            }
        }
    }

    private func buildEntryIfIncluded(
        fullPath: String,
        name: String,
        nameLower: String,
        pathLower: String,
        relativePathLower: String,
        st: stat,
        parentIsHidden: Bool,
        matcher: ExclusionMatcher,
        pinyinCache: inout [String: PinyinConversionResult]
    ) -> FileEntry? {
        let fileType = st.st_mode & S_IFMT
        let isSymbolicLink = (fileType == S_IFLNK)
        let isDirectory = (fileType == S_IFDIR) && !isSymbolicLink

        if matcher.isExcludedPrecomputed(
            normalizedPathLower: pathLower,
            canonicalPathLower: pathLower,
            nameLower: nameLower,
            isDirectory: isDirectory,
            relativePathLower: relativePathLower
        ) {
            return nil
        }

        let stFlags = flagsProvider?(fullPath) ?? st.st_flags
        let isDataless = (stFlags & Self.datalessFlag) != 0
        let resourceOrFlagHidden = (stFlags & Self.hiddenFlag) != 0
        let effectiveHidden = ExclusionMatcher.isHiddenItem(
            name: name,
            resourceIsHidden: resourceOrFlagHidden,
            parentIsHidden: parentIsHidden
        )

        let size: UInt64 = isDirectory ? 0 : (st.st_size > 0 ? UInt64(st.st_size) : 0)
        let modifiedAt = TimeInterval(st.st_mtimespec.tv_sec)
            + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0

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
            if pinyinCache.count > 10_000 {
                pinyinCache.removeAll(keepingCapacity: true)
            }
            pinyinCache[name] = computed
            pinyinInitials = computed.initials
            pinyinFull = computed.full
        }

        let extLower = isDirectory ? "" : Self.pathExtensionLower(from: nameLower)

        return FileEntry(
            normalizedPath: fullPath,
            name: name,
            nameLower: nameLower,
            extLower: extLower,
            pinyinInitials: pinyinInitials,
            pinyinFull: pinyinFull,
            isDirectory: isDirectory,
            isHidden: effectiveHidden,
            size: size,
            modifiedAt: modifiedAt,
            isDataless: isDataless,
            relativePathLower: relativePathLower
        )
    }

    // MARK: - Static Utilities

    static func detectDataless(
        stFlags: UInt32,
        downloadingStatus: URLUbiquitousItemDownloadingStatus?
    ) -> Bool {
        (stFlags & datalessFlag) != 0 || downloadingStatus == .notDownloaded
    }

    /// Pure-Swift extension extractor matching `(name as NSString).pathExtension` edge cases
    /// on already-lowercased filenames (e.g., `.env` -> `""`, `..foo` -> `""`, `.hidden.txt` -> `"txt"`,
    /// `foo.` -> `""`, `a.tar.gz` -> `"gz"`).
    static func pathExtensionLower(from nameLower: String) -> String {
        let utf8 = nameLower.utf8
        guard let dotIndex = utf8.lastIndex(of: Self.dotByte) else {
            return ""
        }
        let afterDot = utf8.index(after: dotIndex)
        guard afterDot < utf8.endIndex else {
            return ""
        }
        // Match NSString.pathExtension: leading dots alone (e.g. ".env", "..foo") have no extension.
        guard utf8[..<dotIndex].contains(where: { $0 != Self.dotByte }) else {
            return ""
        }
        return String(decoding: utf8[afterDot...], as: UTF8.self)
    }

    private static func strictRelativePath(_ fullPath: String, underCanonicalRoot root: String) -> String? {
        if fullPath == root {
            return nil
        }
        if root == "/" {
            guard fullPath.hasPrefix("/"), fullPath.count > 1 else { return nil }
            return String(fullPath.dropFirst())
        }
        let prefix = root.hasSuffix("/") ? root : (root + "/")
        guard fullPath.hasPrefix(prefix) else { return nil }
        return String(fullPath.dropFirst(prefix.count))
    }
}
