import Darwin
import Foundation

/// Compact arena-backed storage for a single indexed folder bucket.
///
/// Design:
/// - Immutable reference-counted `Base` holds flat byte arenas (`dirRawArena`, `dirLowerArena`,
///   `nameArena`, `nameLowerArena`, `pinyinArena`) and fixed-width 40-byte `CompactRecord` structs.
/// - Incremental mutations (FSEvents create/modify/delete) update only the lightweight value-type
///   overlay (`deletedBaseIndices` + `upsertedByPath`), avoiding CoW copies of `Base`.
/// - When overlay churn reaches `compactionThreshold`, `compacted()` rebuilds a fresh `Base`
///   without materializing surviving standard records into `FileEntry`.
struct CompactFolderIndex: Sendable {
    static let defaultCompactionThreshold = 2_048

    static let noSeparateLowerOffset: UInt32 = UInt32.max
    static let noPinyinIndex: UInt32 = UInt32.max

    enum RecordFlag {
        static let isDirectory: UInt16 = 1 << 0
        static let isHidden: UInt16 = 1 << 1
        static let isDataless: UInt16 = 1 << 2
        static let hasRelativePathLower: UInt16 = 1 << 3
        static let hasCustomOverride: UInt16 = 1 << 4
        static let isNameLowerASCII: UInt16 = 1 << 5
        static let isNameASCII: UInt16 = 1 << 6
        static let semanticMask: UInt16 = isDirectory | isHidden | isDataless | hasRelativePathLower
    }

    /// 40-byte fixed-stride primary record.
    struct CompactRecord: Sendable, Equatable {
        let size: UInt64
        let modifiedAt: Double
        let parentDirID: UInt32
        let nameOffset: UInt32
        let nameLowerOffset: UInt32 // UInt32.max => identical to nameArena[nameOffset ..< nameOffset + nameLen]
        let pinyinIndex: UInt32     // UInt32.max => no pinyin
        let nameLen: UInt16
        let nameLowerLen: UInt16
        let extLen: UInt16          // 0 => no extension; else last extLen bytes of nameLower
        let flags: UInt16

        @inline(__always) var isDirectory: Bool { (flags & RecordFlag.isDirectory) != 0 }
        @inline(__always) var isHidden: Bool { (flags & RecordFlag.isHidden) != 0 }
        @inline(__always) var isDataless: Bool { (flags & RecordFlag.isDataless) != 0 }
        @inline(__always) var hasRelativePathLower: Bool { (flags & RecordFlag.hasRelativePathLower) != 0 }
        @inline(__always) var hasCustomOverride: Bool { (flags & RecordFlag.hasCustomOverride) != 0 }
        @inline(__always) var isNameLowerASCII: Bool { (flags & RecordFlag.isNameLowerASCII) != 0 }
        @inline(__always) var isNameASCII: Bool { (flags & RecordFlag.isNameASCII) != 0 }
    }

    /// 12-byte span describing a unique relative parent directory (ID 0 is always empty `""`).
    struct DirSpan: Sendable, Equatable {
        let rawOffset: UInt32
        let lowerOffset: UInt32 // UInt32.max => identical to dirRawArena[rawOffset ..< rawOffset + rawLen]
        let rawLen: UInt16
        let lowerLen: UInt16
    }

    /// 12-byte span describing sparse pinyin data (allocated only for entries with non-empty pinyin).
    struct PinyinSpan: Sendable, Equatable {
        let initOffset: UInt32
        let fullOffset: UInt32
        let initLen: UInt16
        let fullLen: UInt16
    }

    /// Immutable, thread-safe shared backing store.
    final class Base: @unchecked Sendable {
        let basePrefix: String
        let basePrefixUTF8: [UInt8]
        let basePrefixLowerUTF8: [UInt8]
        let isBasePrefixASCII: Bool

        let dirRawArena: [UInt8]
        let dirLowerArena: [UInt8]
        let dirSpans: [DirSpan]
        let hasNonASCIIDirs: Bool
        let dirIsASCII: [Bool]?

        let nameArena: [UInt8]
        let nameLowerArena: [UInt8]
        let hasNonASCIINames: Bool

        let pinyinArena: [UInt8]
        let pinyinSpans: [PinyinSpan]

        let records: [CompactRecord]
        let customOverrides: [Int: FileEntry]

        @inline(__always)
        var isAllStandardASCII: Bool {
            isBasePrefixASCII && !hasNonASCIIDirs && !hasNonASCIINames
        }

        init(
            basePrefix: String,
            dirRawArena: [UInt8],
            dirLowerArena: [UInt8],
            dirSpans: [DirSpan],
            nameArena: [UInt8],
            nameLowerArena: [UInt8],
            pinyinArena: [UInt8],
            pinyinSpans: [PinyinSpan],
            records: [CompactRecord],
            customOverrides: [Int: FileEntry]
        ) {
            self.basePrefix = basePrefix
            let prefixUTF8 = Array(basePrefix.utf8)
            self.basePrefixUTF8 = prefixUTF8
            self.basePrefixLowerUTF8 = Array(StringNormalization.precomposedLower(basePrefix).utf8)
            self.isBasePrefixASCII = prefixUTF8.allSatisfy { $0 < 0x80 }
            self.dirRawArena = dirRawArena
            self.dirLowerArena = dirLowerArena
            self.dirSpans = dirSpans
            let nonASCIIDirs = dirRawArena.contains { $0 >= 0x80 }
            self.hasNonASCIIDirs = nonASCIIDirs
            if nonASCIIDirs {
                var flags = [Bool](repeating: true, count: dirSpans.count)
                dirRawArena.withUnsafeBufferPointer { buf in
                    guard let basePtr = buf.baseAddress else { return }
                    for id in 1..<dirSpans.count {
                        let span = dirSpans[id]
                        let slice = UnsafeBufferPointer(
                            start: basePtr.advanced(by: Int(span.rawOffset)),
                            count: Int(span.rawLen)
                        )
                        flags[id] = CompactFolderIndex.isAllASCII(slice)
                    }
                }
                self.dirIsASCII = flags
            } else {
                self.dirIsASCII = nil
            }
            self.nameArena = nameArena
            self.nameLowerArena = nameLowerArena
            self.hasNonASCIINames = nameArena.contains { $0 >= 0x80 }
            self.pinyinArena = pinyinArena
            self.pinyinSpans = pinyinSpans
            self.records = records
            self.customOverrides = customOverrides
        }

        @inline(__always)
        func isDirRawASCII(id: UInt32) -> Bool {
            guard let flags = dirIsASCII else { return true }
            return flags[Int(id)]
        }

        static func empty(basePrefix: String = "") -> Base {
            Base(
                basePrefix: basePrefix,
                dirRawArena: [],
                dirLowerArena: [],
                dirSpans: [DirSpan(rawOffset: 0, lowerOffset: CompactFolderIndex.noSeparateLowerOffset, rawLen: 0, lowerLen: 0)],
                nameArena: [],
                nameLowerArena: [],
                pinyinArena: [],
                pinyinSpans: [],
                records: [],
                customOverrides: [:]
            )
        }

        /// Approximate heap byte footprint of the backing arenas and tables (useful for diagnostics & benchmarks).
        var estimatedMemoryBytes: Int {
            let recordBytes = records.count * MemoryLayout<CompactRecord>.stride
            let dirSpanBytes = dirSpans.count * MemoryLayout<DirSpan>.stride
            let pinyinSpanBytes = pinyinSpans.count * MemoryLayout<PinyinSpan>.stride
            let arenaBytes = basePrefixUTF8.count
                + basePrefixLowerUTF8.count
                + dirRawArena.count
                + dirLowerArena.count
                + nameArena.count
                + nameLowerArena.count
                + pinyinArena.count
            let overrideBytes = customOverrides.count * (MemoryLayout<FileEntry>.stride + 128)
            return recordBytes + dirSpanBytes + pinyinSpanBytes + arenaBytes + overrideBytes
        }

        // MARK: - Zero-Copy Buffer Accessors

        @inline(__always)
        func withDirRawBytes<T>(id: UInt32, _ body: (UnsafeBufferPointer<UInt8>) -> T) -> T {
            let span = dirSpans[Int(id)]
            let len = Int(span.rawLen)
            if len == 0 {
                return body(UnsafeBufferPointer(start: nil, count: 0))
            }
            let offset = Int(span.rawOffset)
            return dirRawArena.withUnsafeBufferPointer { buf in
                body(UnsafeBufferPointer(start: buf.baseAddress?.advanced(by: offset), count: len))
            }
        }

        @inline(__always)
        func withDirLowerBytes<T>(id: UInt32, _ body: (UnsafeBufferPointer<UInt8>) -> T) -> T {
            let span = dirSpans[Int(id)]
            let len = Int(span.lowerLen)
            if len == 0 {
                return body(UnsafeBufferPointer(start: nil, count: 0))
            }
            if span.lowerOffset == CompactFolderIndex.noSeparateLowerOffset {
                let offset = Int(span.rawOffset)
                return dirRawArena.withUnsafeBufferPointer { buf in
                    body(UnsafeBufferPointer(start: buf.baseAddress?.advanced(by: offset), count: len))
                }
            } else {
                let offset = Int(span.lowerOffset)
                return dirLowerArena.withUnsafeBufferPointer { buf in
                    body(UnsafeBufferPointer(start: buf.baseAddress?.advanced(by: offset), count: len))
                }
            }
        }

        @inline(__always)
        func withNameBytes<T>(record: CompactRecord, _ body: (UnsafeBufferPointer<UInt8>) -> T) -> T {
            let len = Int(record.nameLen)
            if len == 0 {
                return body(UnsafeBufferPointer(start: nil, count: 0))
            }
            let offset = Int(record.nameOffset)
            return nameArena.withUnsafeBufferPointer { buf in
                body(UnsafeBufferPointer(start: buf.baseAddress?.advanced(by: offset), count: len))
            }
        }

        @inline(__always)
        func withNameLowerBytes<T>(record: CompactRecord, _ body: (UnsafeBufferPointer<UInt8>) -> T) -> T {
            let len = Int(record.nameLowerLen)
            if len == 0 {
                return body(UnsafeBufferPointer(start: nil, count: 0))
            }
            if record.nameLowerOffset == CompactFolderIndex.noSeparateLowerOffset {
                let offset = Int(record.nameOffset)
                return nameArena.withUnsafeBufferPointer { buf in
                    body(UnsafeBufferPointer(start: buf.baseAddress?.advanced(by: offset), count: len))
                }
            } else {
                let offset = Int(record.nameLowerOffset)
                return nameLowerArena.withUnsafeBufferPointer { buf in
                    body(UnsafeBufferPointer(start: buf.baseAddress?.advanced(by: offset), count: len))
                }
            }
        }

        @inline(__always)
        func withExtLowerBytes<T>(record: CompactRecord, _ body: (UnsafeBufferPointer<UInt8>) -> T) -> T {
            let extLen = Int(record.extLen)
            let nameLowerLen = Int(record.nameLowerLen)
            guard extLen > 0, extLen <= nameLowerLen else {
                return body(UnsafeBufferPointer(start: nil, count: 0))
            }
            let startDelta = nameLowerLen - extLen
            if record.nameLowerOffset == CompactFolderIndex.noSeparateLowerOffset {
                let offset = Int(record.nameOffset) + startDelta
                return nameArena.withUnsafeBufferPointer { buf in
                    body(UnsafeBufferPointer(start: buf.baseAddress?.advanced(by: offset), count: extLen))
                }
            } else {
                let offset = Int(record.nameLowerOffset) + startDelta
                return nameLowerArena.withUnsafeBufferPointer { buf in
                    body(UnsafeBufferPointer(start: buf.baseAddress?.advanced(by: offset), count: extLen))
                }
            }
        }

        @inline(__always)
        func withPinyinBytes<T>(
            record: CompactRecord,
            _ body: (UnsafeBufferPointer<UInt8>, UnsafeBufferPointer<UInt8>) -> T
        ) -> T {
            if record.pinyinIndex == CompactFolderIndex.noPinyinIndex {
                let empty = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
                return body(empty, empty)
            }
            let span = pinyinSpans[Int(record.pinyinIndex)]
            let initLen = Int(span.initLen)
            let fullLen = Int(span.fullLen)
            return pinyinArena.withUnsafeBufferPointer { buf in
                let initBuf = initLen == 0
                    ? UnsafeBufferPointer<UInt8>(start: nil, count: 0)
                    : UnsafeBufferPointer(start: buf.baseAddress?.advanced(by: Int(span.initOffset)), count: initLen)
                let fullBuf = fullLen == 0
                    ? UnsafeBufferPointer<UInt8>(start: nil, count: 0)
                    : UnsafeBufferPointer(start: buf.baseAddress?.advanced(by: Int(span.fullOffset)), count: fullLen)
                return body(initBuf, fullBuf)
            }
        }

        /// Scoped, non-escaping zero-closure view over all read-only arenas in `Base`.
        /// Avoids per-record closure and Array borrow overhead in tight search loops.
        struct ArenaBuffers {
            let records: UnsafeBufferPointer<CompactRecord>
            let dirRaw: UnsafeBufferPointer<UInt8>
            let dirLower: UnsafeBufferPointer<UInt8>
            let dirSpans: UnsafeBufferPointer<DirSpan>
            let name: UnsafeBufferPointer<UInt8>
            let nameLower: UnsafeBufferPointer<UInt8>
            let pinyin: UnsafeBufferPointer<UInt8>
            let pinyinSpans: UnsafeBufferPointer<PinyinSpan>

            @inline(__always)
            func dirLowerSlice(id: UInt32) -> UnsafeBufferPointer<UInt8> {
                let span = dirSpans[Int(id)]
                let len = Int(span.lowerLen)
                if len == 0 { return UnsafeBufferPointer(start: nil, count: 0) }
                if span.lowerOffset == CompactFolderIndex.noSeparateLowerOffset {
                    return UnsafeBufferPointer(start: dirRaw.baseAddress?.advanced(by: Int(span.rawOffset)), count: len)
                }
                return UnsafeBufferPointer(start: dirLower.baseAddress?.advanced(by: Int(span.lowerOffset)), count: len)
            }

            @inline(__always)
            func nameLowerSlice(record: CompactRecord) -> UnsafeBufferPointer<UInt8> {
                let len = Int(record.nameLowerLen)
                if len == 0 { return UnsafeBufferPointer(start: nil, count: 0) }
                if record.nameLowerOffset == CompactFolderIndex.noSeparateLowerOffset {
                    return UnsafeBufferPointer(start: name.baseAddress?.advanced(by: Int(record.nameOffset)), count: len)
                }
                return UnsafeBufferPointer(start: nameLower.baseAddress?.advanced(by: Int(record.nameLowerOffset)), count: len)
            }

            @inline(__always)
            func extLowerSlice(record: CompactRecord) -> UnsafeBufferPointer<UInt8> {
                let extLen = Int(record.extLen)
                let nameLowerLen = Int(record.nameLowerLen)
                guard extLen > 0, extLen <= nameLowerLen else {
                    return UnsafeBufferPointer(start: nil, count: 0)
                }
                let startDelta = nameLowerLen - extLen
                if record.nameLowerOffset == CompactFolderIndex.noSeparateLowerOffset {
                    return UnsafeBufferPointer(start: name.baseAddress?.advanced(by: Int(record.nameOffset) + startDelta), count: extLen)
                }
                return UnsafeBufferPointer(start: nameLower.baseAddress?.advanced(by: Int(record.nameLowerOffset) + startDelta), count: extLen)
            }

            @inline(__always)
            func pinyinSlices(record: CompactRecord) -> (UnsafeBufferPointer<UInt8>, UnsafeBufferPointer<UInt8>) {
                if record.pinyinIndex == CompactFolderIndex.noPinyinIndex {
                    let empty = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
                    return (empty, empty)
                }
                let span = pinyinSpans[Int(record.pinyinIndex)]
                let initLen = Int(span.initLen)
                let fullLen = Int(span.fullLen)
                let initBuf = initLen == 0
                    ? UnsafeBufferPointer<UInt8>(start: nil, count: 0)
                    : UnsafeBufferPointer(start: pinyin.baseAddress?.advanced(by: Int(span.initOffset)), count: initLen)
                let fullBuf = fullLen == 0
                    ? UnsafeBufferPointer<UInt8>(start: nil, count: 0)
                    : UnsafeBufferPointer(start: pinyin.baseAddress?.advanced(by: Int(span.fullOffset)), count: fullLen)
                return (initBuf, fullBuf)
            }
        }

        @inline(__always)
        func withArenaBuffers<T>(_ body: (ArenaBuffers) -> T) -> T {
            records.withUnsafeBufferPointer { recordsBuf in
                dirRawArena.withUnsafeBufferPointer { dirRawBuf in
                    dirLowerArena.withUnsafeBufferPointer { dirLowerBuf in
                        dirSpans.withUnsafeBufferPointer { dirSpansBuf in
                            nameArena.withUnsafeBufferPointer { nameBuf in
                                nameLowerArena.withUnsafeBufferPointer { nameLowerBuf in
                                    pinyinArena.withUnsafeBufferPointer { pinyinBuf in
                                        pinyinSpans.withUnsafeBufferPointer { pinyinSpansBuf in
                                            body(
                                                ArenaBuffers(
                                                    records: recordsBuf,
                                                    dirRaw: dirRawBuf,
                                                    dirLower: dirLowerBuf,
                                                    dirSpans: dirSpansBuf,
                                                    name: nameBuf,
                                                    nameLower: nameLowerBuf,
                                                    pinyin: pinyinBuf,
                                                    pinyinSpans: pinyinSpansBuf
                                                )
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // MARK: - On-Demand Materialization

        func materializePath(at index: Int) -> String {
            let record = records[index]
            if record.hasCustomOverride, let custom = customOverrides[index] {
                return custom.path
            }
            let dirSpan = dirSpans[Int(record.parentDirID)]
            let dirLen = Int(dirSpan.rawLen)
            let nameLen = Int(record.nameLen)
            let totalLen = basePrefixUTF8.count + (dirLen > 0 ? dirLen + 1 : 0) + nameLen
            return String(unsafeUninitializedCapacity: totalLen) { dest in
                var pos = 0
                if !basePrefixUTF8.isEmpty {
                    basePrefixUTF8.withUnsafeBufferPointer { src in
                        if let srcBase = src.baseAddress, let dstBase = dest.baseAddress {
                            memcpy(dstBase, srcBase, src.count)
                        }
                    }
                    pos += basePrefixUTF8.count
                }
                if dirLen > 0 {
                    let dirOffset = Int(dirSpan.rawOffset)
                    dirRawArena.withUnsafeBufferPointer { src in
                        if let srcBase = src.baseAddress, let dstBase = dest.baseAddress {
                            memcpy(dstBase.advanced(by: pos), srcBase.advanced(by: dirOffset), dirLen)
                        }
                    }
                    pos += dirLen
                    dest[pos] = 0x2F // "/"
                    pos += 1
                }
                if nameLen > 0 {
                    let nameOffset = Int(record.nameOffset)
                    nameArena.withUnsafeBufferPointer { src in
                        if let srcBase = src.baseAddress, let dstBase = dest.baseAddress {
                            memcpy(dstBase.advanced(by: pos), srcBase.advanced(by: nameOffset), nameLen)
                        }
                    }
                    pos += nameLen
                }
                return pos
            }
        }

        func materializeNameLower(at index: Int) -> String {
            let record = records[index]
            if record.hasCustomOverride, let custom = customOverrides[index] {
                return custom.nameLower
            }
            return withNameLowerBytes(record: record) { buf in
                String(decoding: buf, as: UTF8.self)
            }
        }

        func materializeEntry(at index: Int) -> FileEntry {
            let record = records[index]
            if record.hasCustomOverride, let custom = customOverrides[index] {
                return custom
            }

            let fullPath = materializePath(at: index)
            let name = withNameBytes(record: record) { String(decoding: $0, as: UTF8.self) }
            let nameLower: String
            if record.nameLowerOffset == CompactFolderIndex.noSeparateLowerOffset {
                nameLower = name
            } else {
                nameLower = withNameLowerBytes(record: record) { String(decoding: $0, as: UTF8.self) }
            }

            let extLower: String
            if record.extLen == 0 {
                extLower = ""
            } else {
                extLower = withExtLowerBytes(record: record) { String(decoding: $0, as: UTF8.self) }
            }

            let relativePathLower: String?
            if record.hasRelativePathLower {
                let dirSpan = dirSpans[Int(record.parentDirID)]
                let dirLowerLen = Int(dirSpan.lowerLen)
                if dirLowerLen == 0 {
                    relativePathLower = nameLower
                } else {
                    let nameLowerLen = Int(record.nameLowerLen)
                    let totalLen = dirLowerLen + 1 + nameLowerLen
                    relativePathLower = String(unsafeUninitializedCapacity: totalLen) { dest in
                        var pos = 0
                        withDirLowerBytes(id: record.parentDirID) { dirBuf in
                            if let srcBase = dirBuf.baseAddress, let dstBase = dest.baseAddress {
                                memcpy(dstBase, srcBase, dirLowerLen)
                            }
                        }
                        pos += dirLowerLen
                        dest[pos] = 0x2F // "/"
                        pos += 1
                        withNameLowerBytes(record: record) { nameBuf in
                            if let srcBase = nameBuf.baseAddress, let dstBase = dest.baseAddress, nameLowerLen > 0 {
                                memcpy(dstBase.advanced(by: pos), srcBase, nameLowerLen)
                            }
                        }
                        pos += nameLowerLen
                        return pos
                    }
                }
            } else {
                relativePathLower = nil
            }

            let pinyinInitials: String
            let pinyinFull: String
            if record.pinyinIndex == CompactFolderIndex.noPinyinIndex {
                pinyinInitials = ""
                pinyinFull = ""
            } else {
                (pinyinInitials, pinyinFull) = withPinyinBytes(record: record) { initBuf, fullBuf in
                    let initials = initBuf.isEmpty ? "" : String(decoding: initBuf, as: UTF8.self)
                    let full = fullBuf.isEmpty ? "" : String(decoding: fullBuf, as: UTF8.self)
                    return (initials, full)
                }
            }

            return FileEntry(
                normalizedPath: fullPath,
                name: name,
                nameLower: nameLower,
                extLower: extLower,
                pinyinInitials: pinyinInitials,
                pinyinFull: pinyinFull,
                isDirectory: record.isDirectory,
                isHidden: record.isHidden,
                size: record.size,
                modifiedAt: record.modifiedAt,
                isDataless: record.isDataless,
                relativePathLower: relativePathLower
            )
        }

        // MARK: - Byte-Level Lookup Helpers (Zero String Allocation)

        /// Finds all base record indices whose full path equals `path` (usually 0 or 1).
        /// Uses zero-allocation UTF-8 `memcmp` for pure-ASCII paths and Unicode canonical equivalence
        /// (NFC == NFD and cross-ASCII canonical equivalents such as U+212A `K` == `"K"`) whenever
        /// either `path` or any part of `Base` contains non-ASCII bytes.
        func findBaseIndices(matchingPath path: String) -> [Int] {
            var matched: [Int] = []
            var mutablePath = path
            let pathIsASCII = mutablePath.withUTF8 { CompactFolderIndex.isAllASCII($0) }

            if pathIsASCII && isBasePrefixASCII {
                var fastDirID: UInt32? = nil
                mutablePath.withUTF8 { pathBuf in
                    // 1a. Fast zero-allocation UTF-8 lookup for pure-ASCII records
                    if !basePrefixUTF8.isEmpty,
                       pathBuf.count > basePrefixUTF8.count,
                       CompactFolderIndex.utf8HasPrefix(pathBuf, basePrefixUTF8),
                       let basePtr = pathBuf.baseAddress {
                        let relBuf = UnsafeBufferPointer(
                            start: basePtr.advanced(by: basePrefixUTF8.count),
                            count: pathBuf.count - basePrefixUTF8.count
                        )
                        let (dirRaw, nameRaw, validStandard) = CompactFolderIndex.splitRelativeUTF8(relBuf)
                        if validStandard,
                           dirRaw.count <= Int(UInt16.max),
                           nameRaw.count <= Int(UInt16.max),
                           let targetDirID = findDirID(matchingRawBytes: dirRaw) {
                            fastDirID = targetDirID
                            let targetNameLen = UInt16(nameRaw.count)
                            nameArena.withUnsafeBufferPointer { arenaBuf in
                                guard let arenaBase = arenaBuf.baseAddress else { return }
                                for idx in 0..<records.count {
                                    let rec = records[idx]
                                    guard !rec.hasCustomOverride,
                                          rec.parentDirID == targetDirID,
                                          rec.nameLen == targetNameLen else {
                                        continue
                                    }
                                    if targetNameLen == 0 {
                                        matched.append(idx)
                                    } else if let nameBase = nameRaw.baseAddress,
                                              memcmp(arenaBase.advanced(by: Int(rec.nameOffset)), nameBase, Int(targetNameLen)) == 0 {
                                        matched.append(idx)
                                    }
                                }
                            }
                        }
                    }
                }

                // 1b. Supplement canonical-equivalence check for non-ASCII dirs or names
                // (e.g. ASCII query "/r/K.txt" matching non-ASCII U+212A "/r/K.txt" or "/r/K/a.txt").
                if (hasNonASCIIDirs || hasNonASCIINames) && !basePrefixUTF8.isEmpty {
                    if basePrefixUTF8.last == 0x2F {
                        let split: (prefixWithSlash: String, leaf: String)? = mutablePath.withUTF8 { pathBuf in
                            guard !pathBuf.isEmpty, let basePtr = pathBuf.baseAddress else { return nil }
                            var slashIdx = pathBuf.count - 1
                            while slashIdx >= 0 && pathBuf[slashIdx] != 0x2F {
                                slashIdx -= 1
                            }
                            guard slashIdx >= 0 else { return nil }
                            let prefixSlice = UnsafeBufferPointer(start: basePtr, count: slashIdx + 1)
                            let leafLen = pathBuf.count - (slashIdx + 1)
                            let leafSlice = leafLen > 0
                                ? UnsafeBufferPointer(start: basePtr.advanced(by: slashIdx + 1), count: leafLen)
                                : UnsafeBufferPointer<UInt8>(start: nil, count: 0)
                            return (
                                String(decoding: prefixSlice, as: UTF8.self),
                                String(decoding: leafSlice, as: UTF8.self)
                            )
                        }

                        if let split {
                            var nonASCIIMatchingDirIDs: Set<UInt32> = []
                            if hasNonASCIIDirs {
                                let targetSlashCount = split.prefixWithSlash.utf8.reduce(0) { $0 + ($1 == 0x2F ? 1 : 0) }
                                let baseSlashCount = basePrefixUTF8.reduce(0) { $0 + ($1 == 0x2F ? 1 : 0) }
                                if targetSlashCount > baseSlashCount {
                                    let expectedDirSlashes = targetSlashCount - baseSlashCount - 1
                                    dirRawArena.withUnsafeBufferPointer { arenaBuf in
                                        guard let arenaBase = arenaBuf.baseAddress else { return }
                                        for dirID in 1..<dirSpans.count {
                                            guard !isDirRawASCII(id: UInt32(dirID)) else { continue }
                                            let span = dirSpans[dirID]
                                            let dLen = Int(span.rawLen)
                                            let dPtr = arenaBase.advanced(by: Int(span.rawOffset))
                                            var slashes = 0
                                            for i in 0..<dLen where dPtr[i] == 0x2F {
                                                slashes += 1
                                            }
                                            guard slashes == expectedDirSlashes else { continue }
                                            let dirStr = String(
                                                decoding: UnsafeBufferPointer(start: dPtr, count: dLen),
                                                as: UTF8.self
                                            )
                                            if (basePrefix + dirStr + "/") == split.prefixWithSlash {
                                                nonASCIIMatchingDirIDs.insert(UInt32(dirID))
                                            }
                                        }
                                    }
                                }
                            }

                            let checkFastDirNonASCIINames = hasNonASCIINames && fastDirID != nil
                            if checkFastDirNonASCIINames || !nonASCIIMatchingDirIDs.isEmpty {
                                for idx in 0..<records.count {
                                    let rec = records[idx]
                                    guard !rec.hasCustomOverride else { continue }
                                    if checkFastDirNonASCIINames && rec.parentDirID == fastDirID && !rec.isNameASCII {
                                        let recName = withNameBytes(record: rec) { String(decoding: $0, as: UTF8.self) }
                                        if recName == split.leaf {
                                            matched.append(idx)
                                        }
                                    } else if !nonASCIIMatchingDirIDs.isEmpty && nonASCIIMatchingDirIDs.contains(rec.parentDirID) {
                                        let recName = withNameBytes(record: rec) { String(decoding: $0, as: UTF8.self) }
                                        if recName == split.leaf {
                                            matched.append(idx)
                                        }
                                    }
                                }
                            }
                        }
                    } else {
                        for idx in 0..<records.count {
                            let rec = records[idx]
                            guard !rec.hasCustomOverride,
                                  (!rec.isNameASCII || !isDirRawASCII(id: rec.parentDirID)) else {
                                continue
                            }
                            if materializePath(at: idx) == path {
                                matched.append(idx)
                            }
                        }
                    }
                }
            } else if !basePrefixUTF8.isEmpty {
                // Unicode canonical-equivalence lookup (handles NFC vs NFD in basePrefix, dir, or filename)
                if basePrefixUTF8.last == 0x2F {
                    let split: (prefixWithSlash: String, leaf: String, leafUTF8Count: Int)? = mutablePath.withUTF8 { pathBuf in
                        guard !pathBuf.isEmpty, let basePtr = pathBuf.baseAddress else { return nil }
                        var slashIdx = pathBuf.count - 1
                        while slashIdx >= 0 && pathBuf[slashIdx] != 0x2F {
                            slashIdx -= 1
                        }
                        guard slashIdx >= 0 else { return nil }
                        let prefixSlice = UnsafeBufferPointer(start: basePtr, count: slashIdx + 1)
                        let leafLen = pathBuf.count - (slashIdx + 1)
                        let leafSlice = leafLen > 0
                            ? UnsafeBufferPointer(start: basePtr.advanced(by: slashIdx + 1), count: leafLen)
                            : UnsafeBufferPointer<UInt8>(start: nil, count: 0)
                        return (
                            String(decoding: prefixSlice, as: UTF8.self),
                            String(decoding: leafSlice, as: UTF8.self),
                            leafLen
                        )
                    }

                    if let split {
                        let targetSlashCount = split.prefixWithSlash.utf8.reduce(0) { $0 + ($1 == 0x2F ? 1 : 0) }
                        let baseSlashCount = basePrefixUTF8.reduce(0) { $0 + ($1 == 0x2F ? 1 : 0) }
                        var matchingDirIDs: Set<UInt32> = []
                        if targetSlashCount == baseSlashCount {
                            if basePrefix == split.prefixWithSlash {
                                matchingDirIDs.insert(0)
                            }
                        } else if targetSlashCount > baseSlashCount {
                            let expectedDirSlashes = targetSlashCount - baseSlashCount - 1
                            dirRawArena.withUnsafeBufferPointer { arenaBuf in
                                guard let arenaBase = arenaBuf.baseAddress else { return }
                                for dirID in 1..<dirSpans.count {
                                    let span = dirSpans[dirID]
                                    let dLen = Int(span.rawLen)
                                    let dPtr = arenaBase.advanced(by: Int(span.rawOffset))
                                    var slashes = 0
                                    for i in 0..<dLen where dPtr[i] == 0x2F {
                                        slashes += 1
                                    }
                                    guard slashes == expectedDirSlashes else { continue }
                                    let dirStr = String(
                                        decoding: UnsafeBufferPointer(start: dPtr, count: dLen),
                                        as: UTF8.self
                                    )
                                    if (basePrefix + dirStr + "/") == split.prefixWithSlash {
                                        matchingDirIDs.insert(UInt32(dirID))
                                    }
                                }
                            }
                        }

                        if !matchingDirIDs.isEmpty {
                            var leafMutable = split.leaf
                            let leafIsASCII = leafMutable.withUTF8 { CompactFolderIndex.isAllASCII($0) }
                            for idx in 0..<records.count {
                                let rec = records[idx]
                                guard !rec.hasCustomOverride, matchingDirIDs.contains(rec.parentDirID) else {
                                    continue
                                }
                                if leafIsASCII && rec.isNameASCII {
                                    guard Int(rec.nameLen) == split.leafUTF8Count else { continue }
                                    let isEqual = leafMutable.withUTF8 { leafBuf in
                                        withNameBytes(record: rec) { nameBuf in
                                            CompactFolderIndex.utf8Equals(nameBuf, leafBuf)
                                        }
                                    }
                                    if isEqual {
                                        matched.append(idx)
                                    }
                                } else {
                                    let recName = withNameBytes(record: rec) { String(decoding: $0, as: UTF8.self) }
                                    if recName == split.leaf {
                                        matched.append(idx)
                                    }
                                }
                            }
                        }
                    }
                } else {
                    for idx in 0..<records.count where !records[idx].hasCustomOverride {
                        if materializePath(at: idx) == path {
                            matched.append(idx)
                        }
                    }
                }
            }

            // 2. Check custom overrides (empty for regular scans; Swift String == handles NFC/NFD)
            if !customOverrides.isEmpty {
                for (idx, entry) in customOverrides where entry.path == path {
                    matched.append(idx)
                }
            }
            return matched
        }

        /// Finds the directory ID whose raw UTF-8 bytes match `target`, if any.
        func findDirID(matchingRawBytes target: UnsafeBufferPointer<UInt8>) -> UInt32? {
            if target.isEmpty {
                return 0
            }
            let targetLen = UInt16(target.count)
            guard let targetBase = target.baseAddress else { return nil }
            return dirRawArena.withUnsafeBufferPointer { arenaBuf in
                guard let arenaBase = arenaBuf.baseAddress else { return nil }
                for id in 1..<dirSpans.count {
                    let span = dirSpans[id]
                    if span.rawLen == targetLen,
                       memcmp(arenaBase.advanced(by: Int(span.rawOffset)), targetBase, Int(targetLen)) == 0 {
                        return UInt32(id)
                    }
                }
                return nil
            }
        }
    }

    // MARK: - Stored State

    private(set) var base: Base
    var deletedBaseIndices: Set<Int>
    var upsertedByPath: [String: FileEntry]
    var compactionThreshold: Int

    init(
        base: Base,
        deletedBaseIndices: Set<Int> = [],
        upsertedByPath: [String: FileEntry] = [:],
        compactionThreshold: Int = CompactFolderIndex.defaultCompactionThreshold
    ) {
        self.base = base
        self.deletedBaseIndices = deletedBaseIndices
        self.upsertedByPath = upsertedByPath
        self.compactionThreshold = max(1, compactionThreshold)
    }

    static func empty(
        basePrefix: String = "",
        compactionThreshold: Int = CompactFolderIndex.defaultCompactionThreshold
    ) -> CompactFolderIndex {
        CompactFolderIndex(
            base: .empty(basePrefix: basePrefix),
            compactionThreshold: compactionThreshold
        )
    }

    static func fromEntries(
        _ entries: [FileEntry],
        basePrefix: String,
        compactionThreshold: Int = CompactFolderIndex.defaultCompactionThreshold
    ) -> CompactFolderIndex {
        var builder = Builder(basePrefix: basePrefix, expectedCount: entries.count)
        for entry in entries {
            builder.appendEntry(entry)
        }
        return CompactFolderIndex(
            base: builder.build(),
            compactionThreshold: compactionThreshold
        )
    }

    // MARK: - Accessors

    var liveCount: Int {
        base.records.count - deletedBaseIndices.count + upsertedByPath.count
    }

    var isEmpty: Bool {
        liveCount == 0
    }

    var hasOverlay: Bool {
        !deletedBaseIndices.isEmpty || !upsertedByPath.isEmpty
    }

    var estimatedMemoryBytes: Int {
        base.estimatedMemoryBytes
            + deletedBaseIndices.count * MemoryLayout<Int>.stride
            + upsertedByPath.count * (MemoryLayout<FileEntry>.stride + 128)
    }

    func materializeEntry(at baseIndex: Int) -> FileEntry {
        base.materializeEntry(at: baseIndex)
    }

    func allEntries() -> [FileEntry] {
        var result: [FileEntry] = []
        result.reserveCapacity(liveCount)
        let hasDeletions = !deletedBaseIndices.isEmpty
        for idx in 0..<base.records.count {
            if hasDeletions && deletedBaseIndices.contains(idx) {
                continue
            }
            result.append(base.materializeEntry(at: idx))
        }
        if !upsertedByPath.isEmpty {
            result.append(contentsOf: upsertedByPath.values)
        }
        return result
    }

    // MARK: - Incremental Queries & Mutations (Zero CoW Copy of Base)

    /// Returns `path -> isHidden` for every path in `paths` that currently exists as a live directory.
    /// Uses a single linear scan over live directory records when `paths.count > 4`, while maintaining
    /// full Unicode canonical equivalence across ASCII and non-ASCII records (e.g. `U+212A K` == `"K"`).
    func directoryHiddenStatus(forPaths paths: Set<String>) -> [String: Bool] {
        guard !paths.isEmpty, liveCount > 0 else { return [:] }
        var result: [String: Bool] = [:]

        if paths.count <= 4 {
            for path in paths {
                if let upserted = upsertedByPath[path] {
                    if upserted.isDirectory {
                        result[path] = upserted.isHidden
                    }
                    continue
                }
                let indices = base.findBaseIndices(matchingPath: path)
                for idx in indices {
                    if deletedBaseIndices.contains(idx) { continue }
                    let rec = base.records[idx]
                    if rec.isDirectory {
                        result[path] = rec.isHidden
                        break
                    }
                }
            }
            return result
        }

        // Batch path (paths.count > 4): resolve overlay hits first, then single-pass live directories in base
        var remainingPaths: [String] = []
        remainingPaths.reserveCapacity(paths.count)
        for path in paths {
            if let upserted = upsertedByPath[path] {
                if upserted.isDirectory {
                    result[path] = upserted.isHidden
                }
                continue
            }
            remainingPaths.append(path)
        }
        guard !remainingPaths.isEmpty else { return result }

        let dirCount = base.dirSpans.count
        var targetDirMask = [Bool](repeating: false, count: dirCount)
        struct ASCIIDirTarget {
            let dirID: UInt32
            let nameBytes: [UInt8]
            let requestedKey: String
        }
        var asciiTargetsByHash: [UInt64: [ASCIIDirTarget]] = [:]
        var dirRawHashToIDs: [UInt64: [UInt32]]? = nil

        // Map canonical path -> caller's requested key (used for non-ASCII records & customOverrides)
        let needsCanonicalMap = !base.isAllStandardASCII || !base.customOverrides.isEmpty
        var canonicalRequestedKey: [String: String] = [:]
        if needsCanonicalMap {
            canonicalRequestedKey.reserveCapacity(remainingPaths.count)
        }

        func resolveASCIIDirID(_ dirRaw: UnsafeBufferPointer<UInt8>) -> UInt32? {
            if dirRaw.isEmpty { return 0 }
            if dirRawHashToIDs == nil {
                var map: [UInt64: [UInt32]] = [:]
                map.reserveCapacity(dirCount)
                base.dirRawArena.withUnsafeBufferPointer { arenaBuf in
                    guard let arenaBase = arenaBuf.baseAddress else { return }
                    for id in 1..<dirCount {
                        let span = base.dirSpans[id]
                        let slice = UnsafeBufferPointer(
                            start: arenaBase.advanced(by: Int(span.rawOffset)),
                            count: Int(span.rawLen)
                        )
                        map[CompactFolderIndex.fnv1a(slice), default: []].append(UInt32(id))
                    }
                }
                dirRawHashToIDs = map
            }
            let h = CompactFolderIndex.fnv1a(dirRaw)
            guard let candidates = dirRawHashToIDs?[h], let targetBase = dirRaw.baseAddress else {
                return nil
            }
            let targetLen = UInt16(dirRaw.count)
            return base.dirRawArena.withUnsafeBufferPointer { arenaBuf -> UInt32? in
                guard let arenaBase = arenaBuf.baseAddress else { return nil }
                for id in candidates {
                    let span = base.dirSpans[Int(id)]
                    if span.rawLen == targetLen,
                       memcmp(arenaBase.advanced(by: Int(span.rawOffset)), targetBase, Int(targetLen)) == 0 {
                        return id
                    }
                }
                return nil
            }
        }

        for requestedKey in remainingPaths {
            if needsCanonicalMap {
                canonicalRequestedKey[requestedKey] = requestedKey
            }
            guard base.isBasePrefixASCII && !base.basePrefixUTF8.isEmpty else { continue }
            // Any pure-ASCII record matches `requestedKey` iff NFC(requestedKey) is pure ASCII and byte-equal.
            var asciiCandidate = StringNormalization.isPureASCII(requestedKey)
                ? requestedKey
                : requestedKey.precomposedStringWithCanonicalMapping
            let candidateIsASCII = asciiCandidate.withUTF8 { CompactFolderIndex.isAllASCII($0) }
            guard candidateIsASCII else { continue }
            asciiCandidate.withUTF8 { pathBuf in
                guard pathBuf.count > base.basePrefixUTF8.count,
                      CompactFolderIndex.utf8HasPrefix(pathBuf, base.basePrefixUTF8),
                      let basePtr = pathBuf.baseAddress else { return }
                let relBuf = UnsafeBufferPointer(
                    start: basePtr.advanced(by: base.basePrefixUTF8.count),
                    count: pathBuf.count - base.basePrefixUTF8.count
                )
                let (dirRaw, nameRaw, valid) = CompactFolderIndex.splitRelativeUTF8(relBuf)
                guard valid,
                      dirRaw.count <= Int(UInt16.max),
                      nameRaw.count <= Int(UInt16.max),
                      let dirID = resolveASCIIDirID(dirRaw) else { return }
                targetDirMask[Int(dirID)] = true
                let keyHash = CompactFolderIndex.combineDirAndNameHash(dirID: dirID, nameHash: CompactFolderIndex.fnv1a(nameRaw))
                asciiTargetsByHash[keyHash, default: []].append(
                    ASCIIDirTarget(dirID: dirID, nameBytes: Array(nameRaw), requestedKey: requestedKey)
                )
            }
        }

        let hasASCIITargets = !asciiTargetsByHash.isEmpty
        let hasDeletions = !deletedBaseIndices.isEmpty

        base.nameArena.withUnsafeBufferPointer { nameArenaBuf in
            let nameArenaBase = nameArenaBuf.baseAddress
            for idx in 0..<base.records.count {
                let rec = base.records[idx]
                guard rec.isDirectory else { continue }
                if hasDeletions && deletedBaseIndices.contains(idx) { continue }

                if rec.hasCustomOverride {
                    if let custom = base.customOverrides[idx],
                       let requestedKey = canonicalRequestedKey[custom.path],
                       result[requestedKey] == nil {
                        result[requestedKey] = custom.isHidden
                    }
                    continue
                }

                let dirID = rec.parentDirID
                if base.isBasePrefixASCII && base.isDirRawASCII(id: dirID) && rec.isNameASCII {
                    guard hasASCIITargets && targetDirMask[Int(dirID)] else { continue }
                    let nameLen = Int(rec.nameLen)
                    let nameSlice = (nameLen > 0 && nameArenaBase != nil)
                        ? UnsafeBufferPointer(start: nameArenaBase!.advanced(by: Int(rec.nameOffset)), count: nameLen)
                        : UnsafeBufferPointer<UInt8>(start: nil, count: 0)
                    let keyHash = CompactFolderIndex.combineDirAndNameHash(dirID: dirID, nameHash: CompactFolderIndex.fnv1a(nameSlice))
                    if let bucket = asciiTargetsByHash[keyHash] {
                        for target in bucket where target.dirID == dirID && target.nameBytes.count == nameLen {
                            let isEq: Bool = (nameLen == 0)
                                ? true
                                : target.nameBytes.withUnsafeBufferPointer { CompactFolderIndex.utf8Equals(nameSlice, $0) }
                            if isEq && result[target.requestedKey] == nil {
                                result[target.requestedKey] = rec.isHidden
                            }
                        }
                    }
                } else if needsCanonicalMap {
                    let fullPath = base.materializePath(at: idx)
                    if let requestedKey = canonicalRequestedKey[fullPath], result[requestedKey] == nil {
                        result[requestedKey] = rec.isHidden
                    }
                }
            }
        }

        return result
    }

    /// Applies an incremental FSEvents delta in place via Overlay + Tombstone, compacting if threshold is reached.
    /// Returns `true` if the bucket content actually changed.
    @discardableResult
    mutating func applyIncrementalDelta(
        removedExact: Set<String>,
        removedPrefixes: [String],
        upsertedByPath deltaUpserts: [String: FileEntry]
    ) -> Bool {
        // Fast path: single create/modify with no deletions
        if removedExact.isEmpty && removedPrefixes.isEmpty && deltaUpserts.count == 1,
           let (path, singleEntry) = deltaUpserts.first {
            if let existingOverlay = upsertedByPath[path] {
                if existingOverlay == singleEntry {
                    return false
                }
                upsertedByPath[path] = singleEntry
                compactIfNeeded()
                return true
            }

            let baseMatches = base.findBaseIndices(matchingPath: path)
            var liveMatchIndex: Int?
            for idx in baseMatches where !deletedBaseIndices.contains(idx) {
                if liveMatchIndex == nil {
                    liveMatchIndex = idx
                }
            }
            if let liveIdx = liveMatchIndex {
                if base.materializeEntry(at: liveIdx) == singleEntry {
                    return false
                }
                for idx in baseMatches {
                    deletedBaseIndices.insert(idx)
                }
            }

            upsertedByPath[path] = singleEntry
            compactIfNeeded()
            return true
        }

        var didChange = false

        // Apply exact & prefix removals to the lightweight overlay dictionary first
        for path in removedExact {
            if upsertedByPath.removeValue(forKey: path) != nil {
                didChange = true
            }
        }
        if !removedPrefixes.isEmpty && !upsertedByPath.isEmpty {
            let keysToRemove = upsertedByPath.keys.filter { key in
                removedPrefixes.contains { CompactFolderIndex.pathHasPrefix(key, prefix: $0) }
            }
            for key in keysToRemove {
                upsertedByPath.removeValue(forKey: key)
                didChange = true
            }
        }

        // Precompute prefix-removal plan over `base.dirSpans` (combining-mark & NFC/NFD safe)
        let dirCount = base.dirSpans.count
        var affectedDirMask = [Bool](repeating: false, count: dirCount)
        var anyDirAffected = false
        var allStandardAffected = false
        var rootRecordPrefixes: [String] = []
        var partialDirPrefixes: [UInt32: [String]] = [:]
        var fallbackRecordPrefixes: [String] = []

        if !removedPrefixes.isEmpty && !base.basePrefix.isEmpty {
            let baseEndsWithSlash = (base.basePrefixUTF8.last == 0x2F)
            for prefix in removedPrefixes {
                if prefix.isEmpty || CompactFolderIndex.pathHasPrefix(base.basePrefix, prefix: prefix) {
                    allStandardAffected = true
                    break
                }
                guard let relPrefixStr = CompactFolderIndex.stripBasePrefix(
                    from: prefix,
                    basePrefix: base.basePrefix,
                    basePrefixUTF8: base.basePrefixUTF8,
                    isBasePrefixASCII: base.isBasePrefixASCII
                ) else {
                    continue
                }
                if !baseEndsWithSlash {
                    fallbackRecordPrefixes.append(prefix)
                    continue
                }
                if relPrefixStr.isEmpty {
                    allStandardAffected = true
                    break
                }

                let prefixIsASCII = StringNormalization.isPureASCII(prefix)
                if prefixIsASCII && base.isBasePrefixASCII && !base.hasNonASCIIDirs {
                    // Pure-ASCII zero-allocation fast path
                    let relPrefixStart = base.basePrefixUTF8.count
                    var mutablePrefix = prefix
                    mutablePrefix.withUTF8 { prefixBuf in
                        guard prefixBuf.count > relPrefixStart,
                              let ptr = prefixBuf.baseAddress else { return }
                        let relPrefix = UnsafeBufferPointer(
                            start: ptr.advanced(by: relPrefixStart),
                            count: prefixBuf.count - relPrefixStart
                        )
                        let endsWithSlash = relPrefix[relPrefix.count - 1] == 0x2F
                        let exactDirLen = endsWithSlash ? (relPrefix.count - 1) : relPrefix.count
                        let exactDir = UnsafeBufferPointer(start: relPrefix.baseAddress, count: exactDirLen)

                        if !endsWithSlash {
                            var hasSlash = false
                            for i in 0..<relPrefix.count where relPrefix[i] == 0x2F {
                                hasSlash = true
                                break
                            }
                            if !hasSlash {
                                rootRecordPrefixes.append(prefix)
                            }
                        }

                        base.dirRawArena.withUnsafeBufferPointer { arenaBuf in
                            guard let arenaBase = arenaBuf.baseAddress else { return }
                            for dirID in 1..<dirCount {
                                if affectedDirMask[dirID] { continue }
                                let span = base.dirSpans[dirID]
                                let dLen = Int(span.rawLen)
                                let dPtr = arenaBase.advanced(by: Int(span.rawOffset))
                                if endsWithSlash {
                                    if dLen == exactDirLen,
                                       exactDirLen > 0,
                                       let exactBase = exactDir.baseAddress,
                                       memcmp(dPtr, exactBase, exactDirLen) == 0 {
                                        affectedDirMask[dirID] = true
                                        anyDirAffected = true
                                    } else if dLen >= relPrefix.count,
                                              let relBase = relPrefix.baseAddress,
                                              memcmp(dPtr, relBase, relPrefix.count) == 0 {
                                        affectedDirMask[dirID] = true
                                        anyDirAffected = true
                                    }
                                } else {
                                    if dLen >= relPrefix.count,
                                       let relBase = relPrefix.baseAddress,
                                       memcmp(dPtr, relBase, relPrefix.count) == 0 {
                                        affectedDirMask[dirID] = true
                                        anyDirAffected = true
                                    } else if dLen < relPrefix.count,
                                              relPrefix[dLen] == 0x2F,
                                              let relBase = relPrefix.baseAddress,
                                              memcmp(dPtr, relBase, dLen) == 0 {
                                        partialDirPrefixes[UInt32(dirID), default: []].append(prefix)
                                    }
                                }
                            }
                        }
                    }
                } else {
                    // Unicode canonical-equivalence & combining-mark-safe path
                    let relHasSlash = relPrefixStr.utf8.contains(0x2F)
                    if !relHasSlash {
                        rootRecordPrefixes.append(prefix)
                    }
                    let endsWithSlash = (relPrefixStr.utf8.last == 0x2F)
                    let exactDir = endsWithSlash
                        ? String(decoding: relPrefixStr.utf8.dropLast(), as: UTF8.self)
                        : ""
                    let relSlashCount = relPrefixStr.utf8.reduce(0) { $0 + ($1 == 0x2F ? 1 : 0) }

                    base.dirRawArena.withUnsafeBufferPointer { arenaBuf in
                        guard let arenaBase = arenaBuf.baseAddress else { return }
                        for dirID in 1..<dirCount {
                            if affectedDirMask[dirID] { continue }
                            let span = base.dirSpans[dirID]
                            let dLen = Int(span.rawLen)
                            let dPtr = arenaBase.advanced(by: Int(span.rawOffset))
                            let dSlice = UnsafeBufferPointer(start: dPtr, count: dLen)
                            if endsWithSlash {
                                if CompactFolderIndex.dirRawMatchesSlashRelPrefix(
                                    dirRaw: dSlice,
                                    exactDir: exactDir,
                                    relSlashCount: relSlashCount
                                ) {
                                    affectedDirMask[dirID] = true
                                    anyDirAffected = true
                                }
                            } else {
                                let dirRawStr = String(decoding: dSlice, as: UTF8.self)
                                let dirWithSlash = base.basePrefix + dirRawStr + "/"
                                if CompactFolderIndex.pathHasPrefix(dirWithSlash, prefix: prefix) {
                                    affectedDirMask[dirID] = true
                                    anyDirAffected = true
                                } else if CompactFolderIndex.pathHasPrefix(prefix, prefix: dirWithSlash) {
                                    partialDirPrefixes[UInt32(dirID), default: []].append(prefix)
                                }
                            }
                        }
                    }
                }
            }
        }

        let hasExtraPrefixChecks = !rootRecordPrefixes.isEmpty
            || !partialDirPrefixes.isEmpty
            || !fallbackRecordPrefixes.isEmpty

        if removedExact.count + deltaUpserts.count <= 4 {
            // Small-batch path
            for path in removedExact {
                for idx in base.findBaseIndices(matchingPath: path) {
                    if deletedBaseIndices.insert(idx).inserted {
                        didChange = true
                    }
                }
            }

            if !removedPrefixes.isEmpty {
                if allStandardAffected {
                    for idx in 0..<base.records.count where !base.records[idx].hasCustomOverride {
                        if deletedBaseIndices.insert(idx).inserted {
                            didChange = true
                        }
                    }
                } else if anyDirAffected || hasExtraPrefixChecks {
                    for idx in 0..<base.records.count {
                        let rec = base.records[idx]
                        guard !rec.hasCustomOverride else { continue }
                        if anyDirAffected && affectedDirMask[Int(rec.parentDirID)] {
                            if deletedBaseIndices.insert(idx).inserted {
                                didChange = true
                            }
                            continue
                        }
                        if hasExtraPrefixChecks {
                            var matchedExtra = false
                            if !fallbackRecordPrefixes.isEmpty {
                                let fullPath = base.materializePath(at: idx)
                                matchedExtra = fallbackRecordPrefixes.contains { CompactFolderIndex.pathHasPrefix(fullPath, prefix: $0) }
                            } else if rec.parentDirID == 0 && !rootRecordPrefixes.isEmpty {
                                let fullPath = base.materializePath(at: idx)
                                matchedExtra = rootRecordPrefixes.contains { CompactFolderIndex.pathHasPrefix(fullPath, prefix: $0) }
                            } else if let dirPrefixes = partialDirPrefixes[rec.parentDirID] {
                                let fullPath = base.materializePath(at: idx)
                                matchedExtra = dirPrefixes.contains { CompactFolderIndex.pathHasPrefix(fullPath, prefix: $0) }
                            }
                            if matchedExtra && deletedBaseIndices.insert(idx).inserted {
                                didChange = true
                            }
                        }
                    }
                }

                if !base.customOverrides.isEmpty {
                    for (idx, entry) in base.customOverrides {
                        if removedPrefixes.contains(where: { CompactFolderIndex.pathHasPrefix(entry.path, prefix: $0) }) {
                            if deletedBaseIndices.insert(idx).inserted {
                                didChange = true
                            }
                        }
                    }
                }
            }

            for (path, entry) in deltaUpserts {
                if let existingOverlay = upsertedByPath[path] {
                    if existingOverlay != entry {
                        upsertedByPath[path] = entry
                        didChange = true
                    }
                    continue
                }
                let baseMatches = base.findBaseIndices(matchingPath: path)
                var liveMatches: [Int] = []
                for idx in baseMatches where !deletedBaseIndices.contains(idx) {
                    liveMatches.append(idx)
                }
                if liveMatches.count == 1 && base.materializeEntry(at: liveMatches[0]) == entry {
                    continue
                }
                for idx in liveMatches {
                    deletedBaseIndices.insert(idx)
                }
                upsertedByPath[path] = entry
                didChange = true
            }
        } else {
            // Large-batch O(N + M) single linear scan over `base.records`
            var forceInsertUpserts: [(String, FileEntry)] = []
            var checkUpserts: [(String, FileEntry)] = []
            var checkUpsertsByPath: [String: Int] = [:]
            checkUpserts.reserveCapacity(deltaUpserts.count)
            checkUpsertsByPath.reserveCapacity(deltaUpserts.count)

            for (path, entry) in deltaUpserts {
                if let existingOverlay = upsertedByPath[path] {
                    if existingOverlay != entry {
                        upsertedByPath[path] = entry
                        didChange = true
                    }
                    continue
                }
                if removedExact.contains(path)
                    || removedPrefixes.contains(where: { CompactFolderIndex.pathHasPrefix(path, prefix: $0) }) {
                    forceInsertUpserts.append((path, entry))
                } else {
                    let uIdx = checkUpserts.count
                    checkUpserts.append((path, entry))
                    checkUpsertsByPath[path] = uIdx
                }
            }

            var targetDirMask = [Bool](repeating: false, count: dirCount)

            // Pure-ASCII target lookup: hash(dirID, nameRaw) -> [(dirID, nameBytes, upsertIdx)]
            // Any pure-ASCII record matches target `B` iff NFC(B) is pure ASCII and byte-equal.
            struct ASCIITarget {
                let dirID: UInt32
                let nameBytes: [UInt8]
                let upsertIdx: Int // -1 => removedExact, >= 0 => checkUpserts[upsertIdx]
            }
            var asciiTargetsByHash: [UInt64: [ASCIITarget]] = [:]
            var dirRawHashToIDs: [UInt64: [UInt32]]? = nil

            // Canonical path lookup for non-ASCII records (handles NFC/NFD & cross-ASCII U+212A == "K")
            let needsCanonicalMap = !base.isAllStandardASCII
            var canonicalTargetsByPath: [String: [Int]] = [:]
            if needsCanonicalMap {
                canonicalTargetsByPath.reserveCapacity(removedExact.count + checkUpserts.count)
            }

            func resolveASCIIDirID(_ dirRaw: UnsafeBufferPointer<UInt8>) -> UInt32? {
                if dirRaw.isEmpty { return 0 }
                if dirRawHashToIDs == nil {
                    var map: [UInt64: [UInt32]] = [:]
                    map.reserveCapacity(dirCount)
                    base.dirRawArena.withUnsafeBufferPointer { arenaBuf in
                        guard let arenaBase = arenaBuf.baseAddress else { return }
                        for id in 1..<dirCount {
                            let span = base.dirSpans[id]
                            let slice = UnsafeBufferPointer(
                                start: arenaBase.advanced(by: Int(span.rawOffset)),
                                count: Int(span.rawLen)
                            )
                            map[CompactFolderIndex.fnv1a(slice), default: []].append(UInt32(id))
                        }
                    }
                    dirRawHashToIDs = map
                }
                let h = CompactFolderIndex.fnv1a(dirRaw)
                guard let candidates = dirRawHashToIDs?[h], let targetBase = dirRaw.baseAddress else {
                    return nil
                }
                let targetLen = UInt16(dirRaw.count)
                return base.dirRawArena.withUnsafeBufferPointer { arenaBuf -> UInt32? in
                    guard let arenaBase = arenaBuf.baseAddress else { return nil }
                    for id in candidates {
                        let span = base.dirSpans[Int(id)]
                        if span.rawLen == targetLen,
                           memcmp(arenaBase.advanced(by: Int(span.rawOffset)), targetBase, Int(targetLen)) == 0 {
                            return id
                        }
                    }
                    return nil
                }
            }

            func indexTarget(path: String, upsertIdx: Int) {
                if needsCanonicalMap {
                    canonicalTargetsByPath[path, default: []].append(upsertIdx)
                }
                guard base.isBasePrefixASCII && !base.basePrefixUTF8.isEmpty else { return }
                var asciiCandidate = StringNormalization.isPureASCII(path)
                    ? path
                    : path.precomposedStringWithCanonicalMapping
                let candidateIsASCII = asciiCandidate.withUTF8 { CompactFolderIndex.isAllASCII($0) }
                guard candidateIsASCII else { return }
                asciiCandidate.withUTF8 { pathBuf in
                    guard pathBuf.count > base.basePrefixUTF8.count,
                          CompactFolderIndex.utf8HasPrefix(pathBuf, base.basePrefixUTF8),
                          let basePtr = pathBuf.baseAddress else { return }
                    let relBuf = UnsafeBufferPointer(
                        start: basePtr.advanced(by: base.basePrefixUTF8.count),
                        count: pathBuf.count - base.basePrefixUTF8.count
                    )
                    let (dirRaw, nameRaw, valid) = CompactFolderIndex.splitRelativeUTF8(relBuf)
                    guard valid,
                          dirRaw.count <= Int(UInt16.max),
                          nameRaw.count <= Int(UInt16.max),
                          let dirID = resolveASCIIDirID(dirRaw) else { return }
                    targetDirMask[Int(dirID)] = true
                    let keyHash = CompactFolderIndex.combineDirAndNameHash(dirID: dirID, nameHash: CompactFolderIndex.fnv1a(nameRaw))
                    asciiTargetsByHash[keyHash, default: []].append(
                        ASCIITarget(dirID: dirID, nameBytes: Array(nameRaw), upsertIdx: upsertIdx)
                    )
                }
            }

            for path in removedExact {
                indexTarget(path: path, upsertIdx: -1)
            }
            for (uIdx, (path, _)) in checkUpserts.enumerated() {
                indexTarget(path: path, upsertIdx: uIdx)
            }

            let hasASCIITargets = !asciiTargetsByHash.isEmpty
            let hasCanonicalTargets = !canonicalTargetsByPath.isEmpty
            var upsertLiveMatches = [[Int]](repeating: [], count: checkUpserts.count)
            let hasDeletionsInitially = !deletedBaseIndices.isEmpty

            // Single linear pass over `base.records`
            base.nameArena.withUnsafeBufferPointer { nameArenaBuf in
                let nameArenaBase = nameArenaBuf.baseAddress
                for idx in 0..<base.records.count {
                    if hasDeletionsInitially && deletedBaseIndices.contains(idx) {
                        continue
                    }
                    let rec = base.records[idx]
                    if rec.hasCustomOverride {
                        guard let custom = base.customOverrides[idx] else { continue }
                        if removedExact.contains(custom.path)
                            || (!removedPrefixes.isEmpty && removedPrefixes.contains(where: { CompactFolderIndex.pathHasPrefix(custom.path, prefix: $0) })) {
                            if deletedBaseIndices.insert(idx).inserted {
                                didChange = true
                            }
                            continue
                        }
                        if let uIdx = checkUpsertsByPath[custom.path] {
                            upsertLiveMatches[uIdx].append(idx)
                        }
                        continue
                    }

                    // Prefix removal check
                    if !removedPrefixes.isEmpty {
                        if allStandardAffected || (anyDirAffected && affectedDirMask[Int(rec.parentDirID)]) {
                            if deletedBaseIndices.insert(idx).inserted {
                                didChange = true
                            }
                            continue
                        }
                        if hasExtraPrefixChecks {
                            var matchedExtra = false
                            if !fallbackRecordPrefixes.isEmpty {
                                let fullPath = base.materializePath(at: idx)
                                matchedExtra = fallbackRecordPrefixes.contains { CompactFolderIndex.pathHasPrefix(fullPath, prefix: $0) }
                            } else if rec.parentDirID == 0 && !rootRecordPrefixes.isEmpty {
                                let fullPath = base.materializePath(at: idx)
                                matchedExtra = rootRecordPrefixes.contains { CompactFolderIndex.pathHasPrefix(fullPath, prefix: $0) }
                            } else if let dirPrefixes = partialDirPrefixes[rec.parentDirID] {
                                let fullPath = base.materializePath(at: idx)
                                matchedExtra = dirPrefixes.contains { CompactFolderIndex.pathHasPrefix(fullPath, prefix: $0) }
                            }
                            if matchedExtra {
                                if deletedBaseIndices.insert(idx).inserted {
                                    didChange = true
                                }
                                continue
                            }
                        }
                    }

                    let dirID = rec.parentDirID
                    if base.isBasePrefixASCII && base.isDirRawASCII(id: dirID) && rec.isNameASCII {
                        // Pure-ASCII record: zero-allocation O(1) lookup
                        guard hasASCIITargets && targetDirMask[Int(dirID)] else {
                            continue
                        }
                        let nameLen = Int(rec.nameLen)
                        let nameSlice = (nameLen > 0 && nameArenaBase != nil)
                            ? UnsafeBufferPointer(start: nameArenaBase!.advanced(by: Int(rec.nameOffset)), count: nameLen)
                            : UnsafeBufferPointer<UInt8>(start: nil, count: 0)
                        let keyHash = CompactFolderIndex.combineDirAndNameHash(dirID: dirID, nameHash: CompactFolderIndex.fnv1a(nameSlice))
                        if let bucket = asciiTargetsByHash[keyHash] {
                            var deletedByExact = false
                            for target in bucket where target.dirID == dirID && target.nameBytes.count == nameLen {
                                let isEq: Bool = (nameLen == 0)
                                    ? true
                                    : target.nameBytes.withUnsafeBufferPointer { CompactFolderIndex.utf8Equals(nameSlice, $0) }
                                if isEq {
                                    if target.upsertIdx < 0 {
                                        deletedByExact = true
                                    } else {
                                        upsertLiveMatches[target.upsertIdx].append(idx)
                                    }
                                }
                            }
                            if deletedByExact && deletedBaseIndices.insert(idx).inserted {
                                didChange = true
                            }
                        }
                    } else if hasCanonicalTargets {
                        // Non-ASCII record (basePrefix, dir, or name): O(1) Swift canonical String lookup
                        let fullPath = base.materializePath(at: idx)
                        if let targets = canonicalTargetsByPath[fullPath] {
                            var deletedByExact = false
                            for t in targets {
                                if t < 0 {
                                    deletedByExact = true
                                } else {
                                    upsertLiveMatches[t].append(idx)
                                }
                            }
                            if deletedByExact && deletedBaseIndices.insert(idx).inserted {
                                didChange = true
                            }
                        }
                    }
                }
            }

            // Apply force-inserted upserts (those also touched by removedExact or removedPrefixes)
            for (path, entry) in forceInsertUpserts {
                upsertedByPath[path] = entry
                didChange = true
            }

            // Resolve remaining upserts against their live base matches
            for (uIdx, (path, entry)) in checkUpserts.enumerated() {
                let liveMatches = upsertLiveMatches[uIdx].filter { !deletedBaseIndices.contains($0) }
                if liveMatches.count == 1 && base.materializeEntry(at: liveMatches[0]) == entry {
                    continue
                }
                for idx in liveMatches {
                    deletedBaseIndices.insert(idx)
                }
                upsertedByPath[path] = entry
                didChange = true
            }
        }

        if didChange {
            compactIfNeeded()
        }
        return didChange
    }

    mutating func compactIfNeeded() {
        if deletedBaseIndices.count + upsertedByPath.count >= compactionThreshold {
            self = compacted()
        }
    }

    /// Rebuilds a fresh compact `Base` containing all live base records and overlay upserts,
    /// without materializing surviving standard base records into `FileEntry`.
    func compacted() -> CompactFolderIndex {
        guard hasOverlay else { return self }

        var builder = Builder(basePrefix: base.basePrefix, expectedCount: liveCount)
        let dirCount = base.dirSpans.count
        var remappedDirIDs = [UInt32](repeating: UInt32.max, count: dirCount)
        remappedDirIDs[0] = 0

        let hasDeletions = !deletedBaseIndices.isEmpty
        for idx in 0..<base.records.count {
            if hasDeletions && deletedBaseIndices.contains(idx) {
                continue
            }
            let rec = base.records[idx]
            if rec.hasCustomOverride, let custom = base.customOverrides[idx] {
                builder.appendEntry(custom)
                continue
            }

            let oldDirID = Int(rec.parentDirID)
            let newDirID: UInt32
            if remappedDirIDs[oldDirID] != UInt32.max {
                newDirID = remappedDirIDs[oldDirID]
            } else {
                newDirID = base.withDirRawBytes(id: rec.parentDirID) { rawBuf in
                    base.withDirLowerBytes(id: rec.parentDirID) { lowerBuf in
                        builder.internDirectoryBytes(
                            raw: rawBuf,
                            lower: lowerBuf,
                            lowerEqualsRaw: base.dirSpans[oldDirID].lowerOffset == CompactFolderIndex.noSeparateLowerOffset
                        )
                    }
                }
                remappedDirIDs[oldDirID] = newDirID
            }

            let appended = base.withNameBytes(record: rec) { nameBuf in
                base.withNameLowerBytes(record: rec) { nameLowerBuf in
                    base.withPinyinBytes(record: rec) { initBuf, fullBuf in
                        builder.appendStandardKnownDir(
                            parentDirID: newDirID,
                            name: nameBuf,
                            nameLower: nameLowerBuf,
                            nameLowerEqualsName: rec.nameLowerOffset == CompactFolderIndex.noSeparateLowerOffset,
                            extLen: rec.extLen,
                            pinyinInitials: initBuf,
                            pinyinFull: fullBuf,
                            isDirectory: rec.isDirectory,
                            isHidden: rec.isHidden,
                            isDataless: rec.isDataless,
                            hasRelativePathLower: rec.hasRelativePathLower,
                            size: rec.size,
                            modifiedAt: rec.modifiedAt,
                            isNameASCII: rec.isNameASCII,
                            isNameLowerASCII: rec.isNameLowerASCII
                        )
                    }
                }
            }
            if !appended {
                builder.appendEntry(base.materializeEntry(at: idx))
            }
        }

        if !upsertedByPath.isEmpty {
            for entry in upsertedByPath.values {
                builder.appendEntry(entry)
            }
        }

        return CompactFolderIndex(
            base: builder.build(),
            compactionThreshold: compactionThreshold
        )
    }

    /// Returns a new compact bucket keeping only entries not excluded by `matcher`.
    func filtered(using matcher: ExclusionMatcher) -> CompactFolderIndex {
        var builder = Builder(basePrefix: base.basePrefix, expectedCount: liveCount)
        let dirCount = base.dirSpans.count
        var remappedDirIDs = [UInt32](repeating: UInt32.max, count: dirCount)
        remappedDirIDs[0] = 0

        let basePrefixLower = StringNormalization.precomposedLower(base.basePrefix)
        var dirLowerStrings = [String?](repeating: nil, count: dirCount)
        dirLowerStrings[0] = ""

        let hasDeletions = !deletedBaseIndices.isEmpty
        for idx in 0..<base.records.count {
            if hasDeletions && deletedBaseIndices.contains(idx) {
                continue
            }
            let rec = base.records[idx]
            if rec.hasCustomOverride, let custom = base.customOverrides[idx] {
                let pathLower = custom.pathLower
                if !matcher.isExcludedPrecomputed(
                    normalizedPathLower: pathLower,
                    canonicalPathLower: pathLower,
                    nameLower: custom.nameLower,
                    isDirectory: custom.isDirectory,
                    relativePathLower: custom.relativePathLower
                ) {
                    builder.appendEntry(custom)
                }
                continue
            }

            let oldDirID = Int(rec.parentDirID)
            let dirLowerStr: String
            if let cached = dirLowerStrings[oldDirID] {
                dirLowerStr = cached
            } else {
                let decoded = base.withDirLowerBytes(id: rec.parentDirID) { String(decoding: $0, as: UTF8.self) }
                dirLowerStrings[oldDirID] = decoded
                dirLowerStr = decoded
            }

            let nameLowerStr = base.withNameLowerBytes(record: rec) { String(decoding: $0, as: UTF8.self) }
            let relLowerStr = dirLowerStr.isEmpty ? nameLowerStr : (dirLowerStr + "/" + nameLowerStr)
            let pathLowerStr = basePrefixLower + relLowerStr

            if matcher.isExcludedPrecomputed(
                normalizedPathLower: pathLowerStr,
                canonicalPathLower: pathLowerStr,
                nameLower: nameLowerStr,
                isDirectory: rec.isDirectory,
                relativePathLower: rec.hasRelativePathLower ? relLowerStr : nil
            ) {
                continue
            }

            let newDirID: UInt32
            if remappedDirIDs[oldDirID] != UInt32.max {
                newDirID = remappedDirIDs[oldDirID]
            } else {
                newDirID = base.withDirRawBytes(id: rec.parentDirID) { rawBuf in
                    base.withDirLowerBytes(id: rec.parentDirID) { lowerBuf in
                        builder.internDirectoryBytes(
                            raw: rawBuf,
                            lower: lowerBuf,
                            lowerEqualsRaw: base.dirSpans[oldDirID].lowerOffset == CompactFolderIndex.noSeparateLowerOffset
                        )
                    }
                }
                remappedDirIDs[oldDirID] = newDirID
            }

            let appended = base.withNameBytes(record: rec) { nameBuf in
                base.withNameLowerBytes(record: rec) { nameLowerBuf in
                    base.withPinyinBytes(record: rec) { initBuf, fullBuf in
                        builder.appendStandardKnownDir(
                            parentDirID: newDirID,
                            name: nameBuf,
                            nameLower: nameLowerBuf,
                            nameLowerEqualsName: rec.nameLowerOffset == CompactFolderIndex.noSeparateLowerOffset,
                            extLen: rec.extLen,
                            pinyinInitials: initBuf,
                            pinyinFull: fullBuf,
                            isDirectory: rec.isDirectory,
                            isHidden: rec.isHidden,
                            isDataless: rec.isDataless,
                            hasRelativePathLower: rec.hasRelativePathLower,
                            size: rec.size,
                            modifiedAt: rec.modifiedAt,
                            isNameASCII: rec.isNameASCII,
                            isNameLowerASCII: rec.isNameLowerASCII
                        )
                    }
                }
            }
            if !appended {
                builder.appendEntry(base.materializeEntry(at: idx))
            }
        }

        if !upsertedByPath.isEmpty {
            for entry in upsertedByPath.values {
                let pathLower = entry.pathLower
                if !matcher.isExcludedPrecomputed(
                    normalizedPathLower: pathLower,
                    canonicalPathLower: pathLower,
                    nameLower: entry.nameLower,
                    isDirectory: entry.isDirectory,
                    relativePathLower: entry.relativePathLower
                ) {
                    builder.appendEntry(entry)
                }
            }
        }

        return CompactFolderIndex(
            base: builder.build(),
            compactionThreshold: compactionThreshold
        )
    }

    // MARK: - Content Equality (Zero-FileEntry Compact Comparison)

    func contentEquals(_ other: CompactFolderIndex) -> Bool {
        guard self.liveCount == other.liveCount else { return false }
        let count = self.liveCount
        if count == 0 { return true }

        if !self.hasOverlay && !other.hasOverlay && self.base === other.base {
            return true
        }

        // Normalize to clean compact bases (zero allocation when neither has an overlay;
        // compact byte arenas only when overlay is present — avoids materializing [String: [FileEntry]]).
        let lhsClean = self.hasOverlay ? self.compacted() : self
        let rhsClean = other.hasOverlay ? other.compacted() : other
        let lhsBase = lhsClean.base
        let rhsBase = rhsClean.base

        if lhsBase === rhsBase { return true }
        let sameBasePrefix = (lhsBase.basePrefixUTF8 == rhsBase.basePrefixUTF8)
        if sameBasePrefix && Self.basesEqualInOrder(lhsBase, rhsBase) {
            return true
        }

        // Order-independent compact multiset equality check via 64-bit FNV-1a fingerprints
        var lhsPairs: [(hash: UInt64, index: Int)] = []
        lhsPairs.reserveCapacity(count)
        var lhsSum: UInt64 = 0
        var lhsXor: UInt64 = 0
        for idx in 0..<count {
            let h = Self.recordFingerprint(in: lhsBase, at: idx)
            lhsPairs.append((h, idx))
            lhsSum &+= h
            lhsXor ^= h
        }

        var rhsPairs: [(hash: UInt64, index: Int)] = []
        rhsPairs.reserveCapacity(count)
        var rhsSum: UInt64 = 0
        var rhsXor: UInt64 = 0
        for idx in 0..<count {
            let h = Self.recordFingerprint(in: rhsBase, at: idx)
            rhsPairs.append((h, idx))
            rhsSum &+= h
            rhsXor ^= h
        }

        // Fast O(N) rejection when multiset summaries differ
        guard lhsSum == rhsSum && lhsXor == rhsXor else {
            return false
        }

        lhsPairs.sort { $0.hash < $1.hash }
        rhsPairs.sort { $0.hash < $1.hash }

        var i = 0
        while i < count {
            let h = lhsPairs[i].hash
            guard rhsPairs[i].hash == h else { return false }

            var j = i + 1
            while j < count && lhsPairs[j].hash == h {
                guard rhsPairs[j].hash == h else { return false }
                j += 1
            }

            if j == i + 1 {
                guard Self.recordsEqual(lhsBase, lhsPairs[i].index, rhsBase, rhsPairs[i].index, sameBasePrefix: sameBasePrefix) else {
                    return false
                }
            } else {
                let groupLen = j - i
                var matchedRhs = [Bool](repeating: false, count: groupLen)
                for lOffset in 0..<groupLen {
                    let lIdx = lhsPairs[i + lOffset].index
                    var foundMatch = false
                    for rOffset in 0..<groupLen where !matchedRhs[rOffset] {
                        let rIdx = rhsPairs[i + rOffset].index
                        if Self.recordsEqual(lhsBase, lIdx, rhsBase, rIdx, sameBasePrefix: sameBasePrefix) {
                            matchedRhs[rOffset] = true
                            foundMatch = true
                            break
                        }
                    }
                    guard foundMatch else { return false }
                }
            }
            i = j
        }

        return true
    }

    private static func recordFingerprint(in base: Base, at index: Int) -> UInt64 {
        let rec = base.records[index]
        var hash: UInt64 = 14_695_981_039_346_656_037

        if rec.hasCustomOverride, let custom = base.customOverrides[index] {
            fnv1aUpdateCanonicalString(&hash, custom.path)
            fnv1aUpdate(&hash, byte: 0xFF)
            fnv1aUpdateCanonicalString(&hash, custom.name)
            fnv1aUpdate(&hash, byte: 0xFF)
            fnv1aUpdateCanonicalString(&hash, custom.nameLower)
            fnv1aUpdate(&hash, byte: 0xFF)
            fnv1aUpdateCanonicalString(&hash, custom.extLower)
            fnv1aUpdate(&hash, byte: 0xFF)
            if let relStr = custom.relativePathLower {
                fnv1aUpdate(&hash, byte: 0xFE)
                fnv1aUpdateCanonicalString(&hash, relStr)
                fnv1aUpdate(&hash, byte: 0xFF)
            } else {
                fnv1aUpdate(&hash, byte: 0xFD)
            }
            fnv1aUpdateCanonicalString(&hash, custom.pinyinInitials)
            fnv1aUpdate(&hash, byte: 0xFF)
            fnv1aUpdateCanonicalString(&hash, custom.pinyinFull)
            fnv1aUpdate(&hash, byte: 0xFF)

            let boolBits: UInt8 = (custom.isDirectory ? 1 : 0)
                | (custom.isHidden ? 2 : 0)
                | (custom.isDataless ? 4 : 0)
            fnv1aUpdate(&hash, byte: boolBits)
            fnv1aUpdate(&hash, uint64: custom.size)
            fnv1aUpdate(&hash, uint64: custom.modifiedAt == 0 ? 0 : custom.modifiedAt.bitPattern)
            return hash
        }

        let dirASCII = base.isDirRawASCII(id: rec.parentDirID)
        let pathASCII = base.isBasePrefixASCII && dirASCII && rec.isNameASCII

        // 1. path (zero-allocation for pure ASCII; canonical NFC UTF-8 for non-ASCII)
        if pathASCII {
            base.basePrefixUTF8.withUnsafeBufferPointer { fnv1aUpdate(&hash, bytes: $0) }
            if rec.parentDirID != 0 {
                base.withDirRawBytes(id: rec.parentDirID) { dirBuf in
                    if !dirBuf.isEmpty {
                        fnv1aUpdate(&hash, bytes: dirBuf)
                        fnv1aUpdate(&hash, byte: 0x2F)
                    }
                }
            }
            base.withNameBytes(record: rec) { fnv1aUpdate(&hash, bytes: $0) }
        } else {
            fnv1aUpdateCanonicalString(&hash, base.materializePath(at: index))
        }
        fnv1aUpdate(&hash, byte: 0xFF)

        // 2. name
        base.withNameBytes(record: rec) { nameBuf in
            if rec.isNameASCII {
                fnv1aUpdate(&hash, bytes: nameBuf)
            } else {
                fnv1aUpdateCanonicalBytes(&hash, bytes: nameBuf)
            }
        }
        fnv1aUpdate(&hash, byte: 0xFF)

        // 3. nameLower, 4. extLower, 5. relativePathLower
        base.withNameLowerBytes(record: rec) { nlBuf in
            if rec.isNameLowerASCII {
                fnv1aUpdate(&hash, bytes: nlBuf)
            } else {
                fnv1aUpdateCanonicalBytes(&hash, bytes: nlBuf)
            }
            fnv1aUpdate(&hash, byte: 0xFF)

            let extLen = Int(rec.extLen)
            if extLen > 0 && extLen <= nlBuf.count, let basePtr = nlBuf.baseAddress {
                let extSlice = UnsafeBufferPointer(start: basePtr.advanced(by: nlBuf.count - extLen), count: extLen)
                if rec.isNameLowerASCII {
                    fnv1aUpdate(&hash, bytes: extSlice)
                } else {
                    fnv1aUpdateCanonicalBytes(&hash, bytes: extSlice)
                }
            }
            fnv1aUpdate(&hash, byte: 0xFF)

            if rec.hasRelativePathLower {
                fnv1aUpdate(&hash, byte: 0xFE)
                if dirASCII && rec.isNameLowerASCII {
                    if rec.parentDirID != 0 {
                        base.withDirLowerBytes(id: rec.parentDirID) { dirLowBuf in
                            if !dirLowBuf.isEmpty {
                                fnv1aUpdate(&hash, bytes: dirLowBuf)
                                fnv1aUpdate(&hash, byte: 0x2F)
                            }
                        }
                    }
                    fnv1aUpdate(&hash, bytes: nlBuf)
                } else {
                    let nameLowerStr = String(decoding: nlBuf, as: UTF8.self)
                    let relStr: String
                    if rec.parentDirID == 0 {
                        relStr = nameLowerStr
                    } else {
                        let dirLowerStr = base.withDirLowerBytes(id: rec.parentDirID) { String(decoding: $0, as: UTF8.self) }
                        relStr = dirLowerStr.isEmpty ? nameLowerStr : (dirLowerStr + "/" + nameLowerStr)
                    }
                    fnv1aUpdateCanonicalString(&hash, relStr)
                }
                fnv1aUpdate(&hash, byte: 0xFF)
            } else {
                fnv1aUpdate(&hash, byte: 0xFD)
            }
        }

        // 6. pinyinInitials, 7. pinyinFull
        if rec.pinyinIndex == noPinyinIndex {
            fnv1aUpdate(&hash, byte: 0xFF)
            fnv1aUpdate(&hash, byte: 0xFF)
        } else {
            base.withPinyinBytes(record: rec) { initBuf, fullBuf in
                fnv1aUpdateCanonicalBytes(&hash, bytes: initBuf)
                fnv1aUpdate(&hash, byte: 0xFF)
                fnv1aUpdateCanonicalBytes(&hash, bytes: fullBuf)
                fnv1aUpdate(&hash, byte: 0xFF)
            }
        }

        let boolBits: UInt8 = (rec.isDirectory ? 1 : 0)
            | (rec.isHidden ? 2 : 0)
            | (rec.isDataless ? 4 : 0)
        fnv1aUpdate(&hash, byte: boolBits)
        fnv1aUpdate(&hash, uint64: rec.size)
        fnv1aUpdate(&hash, uint64: rec.modifiedAt == 0 ? 0 : rec.modifiedAt.bitPattern)
        return hash
    }

    private static func recordsEqual(
        _ lhs: Base,
        _ lIdx: Int,
        _ rhs: Base,
        _ rIdx: Int,
        sameBasePrefix: Bool
    ) -> Bool {
        let lRec = lhs.records[lIdx]
        let rRec = rhs.records[rIdx]
        if lRec.hasCustomOverride || rRec.hasCustomOverride {
            return lhs.materializeEntry(at: lIdx) == rhs.materializeEntry(at: rIdx)
        }
        guard lRec.size == rRec.size,
              lRec.modifiedAt == rRec.modifiedAt,
              (lRec.flags & RecordFlag.semanticMask) == (rRec.flags & RecordFlag.semanticMask),
              (lRec.pinyinIndex == noPinyinIndex) == (rRec.pinyinIndex == noPinyinIndex) else {
            return false
        }

        // Fast zero-allocation path when both records are pure ASCII with identical basePrefix
        let bothPureASCII = sameBasePrefix
            && lhs.isBasePrefixASCII
            && lRec.isNameASCII && rRec.isNameASCII
            && lRec.isNameLowerASCII && rRec.isNameLowerASCII
            && lhs.isDirRawASCII(id: lRec.parentDirID) && rhs.isDirRawASCII(id: rRec.parentDirID)

        if !bothPureASCII {
            // Canonical Swift String equality across NFC/NFD and cross-ASCII equivalents (e.g. U+212A == "K")
            return lhs.materializeEntry(at: lIdx) == rhs.materializeEntry(at: rIdx)
        }

        guard lRec.nameLen == rRec.nameLen,
              lRec.nameLowerLen == rRec.nameLowerLen,
              lRec.extLen == rRec.extLen else {
            return false
        }

        let dirsEqual = lhs.withDirRawBytes(id: lRec.parentDirID) { lRaw in
            rhs.withDirRawBytes(id: rRec.parentDirID) { rRaw in
                utf8Equals(lRaw, rRaw)
            }
        }
        guard dirsEqual else { return false }
        if lRec.hasRelativePathLower {
            let dirsLowerEqual = lhs.withDirLowerBytes(id: lRec.parentDirID) { lLow in
                rhs.withDirLowerBytes(id: rRec.parentDirID) { rLow in
                    utf8Equals(lLow, rLow)
                }
            }
            guard dirsLowerEqual else { return false }
        }

        let namesEqual = lhs.withNameBytes(record: lRec) { lName in
            rhs.withNameBytes(record: rRec) { rName in
                utf8Equals(lName, rName)
            }
        }
        guard namesEqual else { return false }

        if lRec.nameLowerOffset != noSeparateLowerOffset || rRec.nameLowerOffset != noSeparateLowerOffset {
            let lowersEqual = lhs.withNameLowerBytes(record: lRec) { lLow in
                rhs.withNameLowerBytes(record: rRec) { rLow in
                    utf8Equals(lLow, rLow)
                }
            }
            guard lowersEqual else { return false }
        }

        if lRec.pinyinIndex != noPinyinIndex {
            let pinyinsEqual = lhs.withPinyinBytes(record: lRec) { lInit, lFull in
                rhs.withPinyinBytes(record: rRec) { rInit, rFull in
                    utf8Equals(lInit, rInit) && utf8Equals(lFull, rFull)
                }
            }
            guard pinyinsEqual else { return false }
        }

        return true
    }

    private static func basesEqualInOrder(_ lhs: Base, _ rhs: Base) -> Bool {
        let count = lhs.records.count
        guard count == rhs.records.count else { return false }

        // Cache known-equal (lhsDirID -> rhsDirID) mappings to avoid re-comparing identical directories
        var verifiedDirPair: [UInt32: UInt32] = [0: 0]
        var lastLhsDirID: UInt32 = 0
        var lastRhsDirID: UInt32 = 0

        for idx in 0..<count {
            let lRec = lhs.records[idx]
            let rRec = rhs.records[idx]

            if lRec.hasCustomOverride || rRec.hasCustomOverride {
                if lhs.materializeEntry(at: idx) != rhs.materializeEntry(at: idx) {
                    return false
                }
                continue
            }

            guard lRec.size == rRec.size,
                  lRec.modifiedAt == rRec.modifiedAt,
                  lRec.flags == rRec.flags,
                  lRec.nameLen == rRec.nameLen,
                  lRec.nameLowerLen == rRec.nameLowerLen,
                  lRec.extLen == rRec.extLen,
                  (lRec.pinyinIndex == noPinyinIndex) == (rRec.pinyinIndex == noPinyinIndex) else {
                return false
            }

            // Compare parent directory
            if !(lRec.parentDirID == lastLhsDirID && rRec.parentDirID == lastRhsDirID) {
                if verifiedDirPair[lRec.parentDirID] != rRec.parentDirID {
                    let dirsEqual = lhs.withDirRawBytes(id: lRec.parentDirID) { lRaw in
                        rhs.withDirRawBytes(id: rRec.parentDirID) { rRaw in
                            utf8Equals(lRaw, rRaw)
                        }
                    }
                    guard dirsEqual else { return false }
                    let dirsLowerEqual = lhs.withDirLowerBytes(id: lRec.parentDirID) { lLow in
                        rhs.withDirLowerBytes(id: rRec.parentDirID) { rLow in
                            utf8Equals(lLow, rLow)
                        }
                    }
                    guard dirsLowerEqual else { return false }
                    verifiedDirPair[lRec.parentDirID] = rRec.parentDirID
                }
                lastLhsDirID = lRec.parentDirID
                lastRhsDirID = rRec.parentDirID
            }

            // Compare name bytes
            let namesEqual = lhs.withNameBytes(record: lRec) { lName in
                rhs.withNameBytes(record: rRec) { rName in
                    utf8Equals(lName, rName)
                }
            }
            guard namesEqual else { return false }

            // Compare nameLower bytes
            if lRec.nameLowerOffset != noSeparateLowerOffset || rRec.nameLowerOffset != noSeparateLowerOffset {
                let lowersEqual = lhs.withNameLowerBytes(record: lRec) { lLow in
                    rhs.withNameLowerBytes(record: rRec) { rLow in
                        utf8Equals(lLow, rLow)
                    }
                }
                guard lowersEqual else { return false }
            }

            // Compare pinyin bytes if present
            if lRec.pinyinIndex != noPinyinIndex {
                let pinyinsEqual = lhs.withPinyinBytes(record: lRec) { lInit, lFull in
                    rhs.withPinyinBytes(record: rRec) { rInit, rFull in
                        utf8Equals(lInit, rInit) && utf8Equals(lFull, rFull)
                    }
                }
                guard pinyinsEqual else { return false }
            }
        }

        return true
    }

    // MARK: - Builder

    struct Builder {
        private let basePrefix: String
        private let basePrefixUTF8: [UInt8]

        private var dirRawArena: [UInt8] = []
        private var dirLowerArena: [UInt8] = []
        private var dirSpans: [DirSpan] = [
            DirSpan(rawOffset: 0, lowerOffset: CompactFolderIndex.noSeparateLowerOffset, rawLen: 0, lowerLen: 0)
        ]

        // Open-addressed hash table over `dirRawArena` spans to intern directories with zero String/Array allocations.
        private var dirHashTable: [UInt32] = []
        private var dirHashCount: Int = 0
        private var lastDirID: UInt32 = 0
        private var lastDirRawOffset: Int = 0
        private var lastDirRawLen: Int = 0

        private var nameArena: [UInt8] = []
        private var nameLowerArena: [UInt8] = []

        private var pinyinArena: [UInt8] = []
        private var pinyinSpans: [PinyinSpan] = []

        private var records: [CompactRecord] = []
        private var customOverrides: [Int: FileEntry] = [:]

        // Reusable scratch buffer for ASCII lowercasing
        private var lowerScratch: [UInt8] = []

        init(basePrefix: String, expectedCount: Int = 0) {
            self.basePrefix = basePrefix
            self.basePrefixUTF8 = Array(basePrefix.utf8)
            if expectedCount > 0 {
                records.reserveCapacity(expectedCount)
                nameArena.reserveCapacity(expectedCount * 20)
                dirSpans.reserveCapacity(max(16, expectedCount / 10))
                dirRawArena.reserveCapacity(max(256, expectedCount * 4))
            }
            initDirHashTable(capacity: max(64, Self.nextPowerOfTwo(max(32, expectedCount / 8))))
        }

        private mutating func initDirHashTable(capacity: Int) {
            dirHashTable = [UInt32](repeating: UInt32.max, count: capacity)
            dirHashCount = 0
        }

        private mutating func rehashDirTable() {
            let newCap = dirHashTable.count * 2
            var newTable = [UInt32](repeating: UInt32.max, count: newCap)
            let mask = newCap - 1
            dirRawArena.withUnsafeBufferPointer { arenaBuf in
                guard let arenaBase = arenaBuf.baseAddress else { return }
                for id in 1..<dirSpans.count {
                    let span = dirSpans[id]
                    let slice = UnsafeBufferPointer(
                        start: arenaBase.advanced(by: Int(span.rawOffset)),
                        count: Int(span.rawLen)
                    )
                    var slot = Int(truncatingIfNeeded: CompactFolderIndex.fnv1a(slice)) & mask
                    while newTable[slot] != UInt32.max {
                        slot = (slot + 1) & mask
                    }
                    newTable[slot] = UInt32(id)
                }
            }
            dirHashTable = newTable
        }

        /// Interns a relative directory using pre-computed raw and lower String values.
        /// Returns `nil` if the directory exceeds UInt16 length or UInt32 arena bounds.
        mutating func internDirectory(raw: String, lower: String) -> UInt32? {
            if raw.isEmpty { return 0 }
            var mutRaw = raw
            var mutLower = lower
            return mutRaw.withUTF8 { rawBuf in
                mutLower.withUTF8 { lowerBuf in
                    let same = CompactFolderIndex.utf8Equals(rawBuf, lowerBuf)
                    return internDirectoryBytesChecked(raw: rawBuf, lower: lowerBuf, lowerEqualsRaw: same)
                }
            }
        }

        /// Interns a relative directory directly from raw UTF-8 bytes (computes precomposedLower only on cache miss!).
        mutating func internDirectoryRawBytes(_ raw: UnsafeBufferPointer<UInt8>) -> UInt32? {
            if raw.isEmpty { return 0 }
            guard raw.count <= Int(UInt16.max) else { return nil }

            // Fast MRU hit (common in DFS / snapshot order)
            if lastDirID != 0 && lastDirRawLen == raw.count, let rawBase = raw.baseAddress {
                let isSame = dirRawArena.withUnsafeBufferPointer { arenaBuf -> Bool in
                    guard let arenaBase = arenaBuf.baseAddress else { return false }
                    return memcmp(arenaBase.advanced(by: lastDirRawOffset), rawBase, raw.count) == 0
                }
                if isSame {
                    return lastDirID
                }
            }

            // Lookup in open-addressed hash table
            let hash = CompactFolderIndex.fnv1a(raw)
            let mask = dirHashTable.count - 1
            var slot = Int(truncatingIfNeeded: hash) & mask
            if let foundID = lookupDirSlot(raw: raw, slot: &slot, mask: mask) {
                let span = dirSpans[Int(foundID)]
                lastDirID = foundID
                lastDirRawOffset = Int(span.rawOffset)
                lastDirRawLen = Int(span.rawLen)
                return foundID
            }

            // Miss: compute precomposedLower bytes
            let asciiState = CompactFolderIndex.inspectASCII(raw)
            if asciiState == .pureASCIILower {
                return insertNewDirectory(raw: raw, lower: raw, lowerEqualsRaw: true, slot: slot)
            } else if asciiState == .pureASCIIHasUpper {
                CompactFolderIndex.lowercaseASCII(raw, into: &lowerScratch)
                return lowerScratch.withUnsafeBufferPointer { lowerBuf in
                    insertNewDirectory(raw: raw, lower: lowerBuf, lowerEqualsRaw: false, slot: slot)
                }
            } else {
                let rawStr = String(decoding: raw, as: UTF8.self)
                var lowerStr = StringNormalization.precomposedLower(rawStr)
                return lowerStr.withUTF8 { lowerBuf in
                    guard lowerBuf.count <= Int(UInt16.max) else { return nil }
                    let same = CompactFolderIndex.utf8Equals(raw, lowerBuf)
                    return insertNewDirectory(raw: raw, lower: lowerBuf, lowerEqualsRaw: same, slot: slot)
                }
            }
        }

        /// Interns a relative directory from known raw + lower UTF-8 bytes (used by compaction & filtering).
        mutating func internDirectoryBytes(
            raw: UnsafeBufferPointer<UInt8>,
            lower: UnsafeBufferPointer<UInt8>,
            lowerEqualsRaw: Bool
        ) -> UInt32 {
            internDirectoryBytesChecked(raw: raw, lower: lower, lowerEqualsRaw: lowerEqualsRaw) ?? 0
        }

        private mutating func internDirectoryBytesChecked(
            raw: UnsafeBufferPointer<UInt8>,
            lower: UnsafeBufferPointer<UInt8>,
            lowerEqualsRaw: Bool
        ) -> UInt32? {
            if raw.isEmpty { return 0 }
            guard raw.count <= Int(UInt16.max), lower.count <= Int(UInt16.max) else { return nil }

            if lastDirID != 0 && lastDirRawLen == raw.count, let rawBase = raw.baseAddress {
                let isSame = dirRawArena.withUnsafeBufferPointer { arenaBuf -> Bool in
                    guard let arenaBase = arenaBuf.baseAddress else { return false }
                    return memcmp(arenaBase.advanced(by: lastDirRawOffset), rawBase, raw.count) == 0
                }
                if isSame {
                    return lastDirID
                }
            }

            let hash = CompactFolderIndex.fnv1a(raw)
            let mask = dirHashTable.count - 1
            var slot = Int(truncatingIfNeeded: hash) & mask
            if let foundID = lookupDirSlot(raw: raw, slot: &slot, mask: mask) {
                let span = dirSpans[Int(foundID)]
                lastDirID = foundID
                lastDirRawOffset = Int(span.rawOffset)
                lastDirRawLen = Int(span.rawLen)
                return foundID
            }

            return insertNewDirectory(raw: raw, lower: lower, lowerEqualsRaw: lowerEqualsRaw, slot: slot)
        }

        private func lookupDirSlot(
            raw: UnsafeBufferPointer<UInt8>,
            slot: inout Int,
            mask: Int
        ) -> UInt32? {
            guard let rawBase = raw.baseAddress else { return nil }
            let rawLen = UInt16(raw.count)
            return dirRawArena.withUnsafeBufferPointer { arenaBuf -> UInt32? in
                guard let arenaBase = arenaBuf.baseAddress else { return nil }
                while true {
                    let existing = dirHashTable[slot]
                    if existing == UInt32.max {
                        return nil
                    }
                    let span = dirSpans[Int(existing)]
                    if span.rawLen == rawLen,
                       memcmp(arenaBase.advanced(by: Int(span.rawOffset)), rawBase, Int(rawLen)) == 0 {
                        return existing
                    }
                    slot = (slot + 1) & mask
                }
            }
        }

        private mutating func insertNewDirectory(
            raw: UnsafeBufferPointer<UInt8>,
            lower: UnsafeBufferPointer<UInt8>,
            lowerEqualsRaw: Bool,
            slot: Int
        ) -> UInt32? {
            let nextRawOffset = dirRawArena.count
            let nextLowerOffset = dirLowerArena.count
            guard nextRawOffset + raw.count < Int(UInt32.max),
                  nextLowerOffset + (lowerEqualsRaw ? 0 : lower.count) < Int(UInt32.max),
                  dirSpans.count < Int(UInt32.max) else {
                return nil
            }

            dirRawArena.append(contentsOf: raw)
            let storedLowerOffset: UInt32
            if lowerEqualsRaw {
                storedLowerOffset = CompactFolderIndex.noSeparateLowerOffset
            } else {
                storedLowerOffset = UInt32(nextLowerOffset)
                dirLowerArena.append(contentsOf: lower)
            }

            let newID = UInt32(dirSpans.count)
            dirSpans.append(
                DirSpan(
                    rawOffset: UInt32(nextRawOffset),
                    lowerOffset: storedLowerOffset,
                    rawLen: UInt16(raw.count),
                    lowerLen: UInt16(lower.count)
                )
            )
            dirHashTable[slot] = newID
            dirHashCount += 1
            if dirHashCount * 10 >= dirHashTable.count * 7 {
                rehashDirTable()
            }

            lastDirID = newID
            lastDirRawOffset = nextRawOffset
            lastDirRawLen = raw.count
            return newID
        }

        /// Appends a standard record with an already-interned `parentDirID` (zero String allocation).
        /// Returns `false` if arena bounds, UInt16 lengths, or `extLen <= nameLower.count` invariants would be violated.
        @discardableResult
        mutating func appendStandardKnownDir(
            parentDirID: UInt32,
            name: UnsafeBufferPointer<UInt8>,
            nameLower: UnsafeBufferPointer<UInt8>,
            nameLowerEqualsName: Bool,
            extLen: UInt16,
            pinyinInitials: UnsafeBufferPointer<UInt8>,
            pinyinFull: UnsafeBufferPointer<UInt8>,
            isDirectory: Bool,
            isHidden: Bool,
            isDataless: Bool,
            hasRelativePathLower: Bool,
            size: UInt64,
            modifiedAt: Double,
            isNameASCII: Bool? = nil,
            isNameLowerASCII: Bool? = nil
        ) -> Bool {
            guard name.count <= Int(UInt16.max),
                  nameLower.count <= Int(UInt16.max),
                  Int(extLen) <= nameLower.count,
                  pinyinInitials.count <= Int(UInt16.max),
                  pinyinFull.count <= Int(UInt16.max),
                  nameArena.count + name.count < Int(UInt32.max),
                  nameLowerArena.count + (nameLowerEqualsName ? 0 : nameLower.count) < Int(UInt32.max),
                  pinyinArena.count + pinyinInitials.count + pinyinFull.count < Int(UInt32.max),
                  pinyinSpans.count < Int(UInt32.max) else {
                return false
            }

            let nameOffset = UInt32(nameArena.count)
            nameArena.append(contentsOf: name)

            let nameLowerOffset: UInt32
            if nameLowerEqualsName {
                nameLowerOffset = CompactFolderIndex.noSeparateLowerOffset
            } else {
                nameLowerOffset = UInt32(nameLowerArena.count)
                nameLowerArena.append(contentsOf: nameLower)
            }

            let pinyinIndex: UInt32
            if pinyinInitials.isEmpty && pinyinFull.isEmpty {
                pinyinIndex = CompactFolderIndex.noPinyinIndex
            } else {
                let initOffset = UInt32(pinyinArena.count)
                if !pinyinInitials.isEmpty {
                    pinyinArena.append(contentsOf: pinyinInitials)
                }
                let fullOffset = UInt32(pinyinArena.count)
                if !pinyinFull.isEmpty {
                    pinyinArena.append(contentsOf: pinyinFull)
                }
                pinyinIndex = UInt32(pinyinSpans.count)
                pinyinSpans.append(
                    PinyinSpan(
                        initOffset: initOffset,
                        fullOffset: fullOffset,
                        initLen: UInt16(pinyinInitials.count),
                        fullLen: UInt16(pinyinFull.count)
                    )
                )
            }

            let resolvedNameASCII = isNameASCII ?? CompactFolderIndex.isAllASCII(name)
            let resolvedNameLowerASCII = isNameLowerASCII
                ?? (nameLowerEqualsName ? resolvedNameASCII : CompactFolderIndex.isAllASCII(nameLower))

            var flags: UInt16 = 0
            if isDirectory { flags |= RecordFlag.isDirectory }
            if isHidden { flags |= RecordFlag.isHidden }
            if isDataless { flags |= RecordFlag.isDataless }
            if hasRelativePathLower { flags |= RecordFlag.hasRelativePathLower }
            if resolvedNameLowerASCII { flags |= RecordFlag.isNameLowerASCII }
            if resolvedNameASCII { flags |= RecordFlag.isNameASCII }

            records.append(
                CompactRecord(
                    size: size,
                    modifiedAt: modifiedAt,
                    parentDirID: parentDirID,
                    nameOffset: nameOffset,
                    nameLowerOffset: nameLowerOffset,
                    pinyinIndex: pinyinIndex,
                    nameLen: UInt16(name.count),
                    nameLowerLen: UInt16(nameLower.count),
                    extLen: extLen,
                    flags: flags
                )
            )
            return true
        }

        /// Appends a `FileEntry`, automatically storing standard entries in the compact arenas
        /// and routing non-standard entries (custom overrides / out-of-bucket paths) to `customOverrides`.
        mutating func appendEntry(_ entry: FileEntry) {
            if tryAppendStandardEntry(entry) {
                return
            }
            appendCustomOverride(entry)
        }

        private mutating func tryAppendStandardEntry(_ entry: FileEntry) -> Bool {
            guard !basePrefixUTF8.isEmpty else { return false }

            var pathStr = entry.path
            var nameStr = entry.name
            var nameLowerStr = entry.nameLower
            var extStr = entry.extLower
            var initStr = entry.pinyinInitials
            var fullStr = entry.pinyinFull

            return pathStr.withUTF8 { pathBuf in
                guard pathBuf.count > basePrefixUTF8.count,
                      CompactFolderIndex.utf8HasPrefix(pathBuf, basePrefixUTF8),
                      let basePtr = pathBuf.baseAddress else {
                    return false
                }
                let relBuf = UnsafeBufferPointer(
                    start: basePtr.advanced(by: basePrefixUTF8.count),
                    count: pathBuf.count - basePrefixUTF8.count
                )
                let (dirRaw, nameRaw, valid) = CompactFolderIndex.splitRelativeUTF8(relBuf)
                guard valid else { return false }

                return nameStr.withUTF8 { nameBuf in
                    guard CompactFolderIndex.utf8Equals(nameRaw, nameBuf) else {
                        return false
                    }

                    return nameLowerStr.withUTF8 { nameLowerBuf in
                        // Verify nameLower matches precomposedLower(name) byte-for-byte
                        let nameASCII = CompactFolderIndex.inspectASCII(nameBuf)
                        let isNameASCII = (nameASCII != .nonASCII)
                        let isNameLowerASCII: Bool
                        switch nameASCII {
                        case .pureASCIILower:
                            guard CompactFolderIndex.utf8Equals(nameBuf, nameLowerBuf) else { return false }
                            isNameLowerASCII = true
                        case .pureASCIIHasUpper:
                            CompactFolderIndex.lowercaseASCII(nameBuf, into: &lowerScratch)
                            let lowerMatches = lowerScratch.withUnsafeBufferPointer { expectedBuf in
                                CompactFolderIndex.utf8Equals(nameLowerBuf, expectedBuf)
                            }
                            guard lowerMatches else { return false }
                            isNameLowerASCII = true
                        case .nonASCII:
                            var expectedLower = StringNormalization.precomposedLower(entry.name)
                            let lowerMatches = expectedLower.withUTF8 { expectedBuf in
                                CompactFolderIndex.utf8Equals(nameLowerBuf, expectedBuf)
                            }
                            guard lowerMatches else { return false }
                            isNameLowerASCII = CompactFolderIndex.isAllASCII(nameLowerBuf)
                        }

                        // Verify extLower matches the exact UTF-8 suffix of nameLower (prevents NFC/NFD length mismatch)
                        let extValid = extStr.withUTF8 { extBuf -> (ok: Bool, extLen: UInt16) in
                            guard extBuf.count <= nameLowerBuf.count,
                                  extBuf.count <= Int(UInt16.max) else {
                                return (false, 0)
                            }
                            if entry.isDirectory {
                                return (extBuf.count == 0, 0)
                            }
                            let derivedExtLen = CompactFolderIndex.pathExtensionByteLength(from: nameLowerBuf)
                            guard extBuf.count == derivedExtLen else {
                                return (false, 0)
                            }
                            if extBuf.count > 0 {
                                guard let nlBase = nameLowerBuf.baseAddress else { return (false, 0) }
                                let suffixSlice = UnsafeBufferPointer(
                                    start: nlBase.advanced(by: nameLowerBuf.count - extBuf.count),
                                    count: extBuf.count
                                )
                                guard CompactFolderIndex.utf8Equals(extBuf, suffixSlice) else {
                                    return (false, 0)
                                }
                            }
                            return (true, UInt16(extBuf.count))
                        }
                        guard extValid.ok else { return false }

                        // Verify relativePathLower byte-for-byte if present
                        if var relLower = entry.relativePathLower {
                            let relMatches: Bool
                            if dirRaw.isEmpty {
                                relMatches = relLower.withUTF8 { CompactFolderIndex.utf8Equals($0, nameLowerBuf) }
                            } else {
                                let dirASCII = CompactFolderIndex.inspectASCII(dirRaw)
                                if dirASCII == .pureASCIILower {
                                    relMatches = relLower.withUTF8 { relLowerBuf in
                                        let expectedLen = dirRaw.count + 1 + nameLowerBuf.count
                                        guard relLowerBuf.count == expectedLen,
                                              let rBase = relLowerBuf.baseAddress else { return false }
                                        guard relLowerBuf[dirRaw.count] == 0x2F else { return false }
                                        let rDir = UnsafeBufferPointer(start: rBase, count: dirRaw.count)
                                        let rName = UnsafeBufferPointer(
                                            start: rBase.advanced(by: dirRaw.count + 1),
                                            count: nameLowerBuf.count
                                        )
                                        return CompactFolderIndex.utf8Equals(rDir, dirRaw)
                                            && CompactFolderIndex.utf8Equals(rName, nameLowerBuf)
                                    }
                                } else {
                                    let dirLower = StringNormalization.precomposedLower(String(decoding: dirRaw, as: UTF8.self))
                                    var expectedRelLower = dirLower + "/" + entry.nameLower
                                    relMatches = relLower.withUTF8 { relLowerBuf in
                                        expectedRelLower.withUTF8 { expectedBuf in
                                            CompactFolderIndex.utf8Equals(relLowerBuf, expectedBuf)
                                        }
                                    }
                                }
                            }
                            guard relMatches else { return false }
                        }

                        guard let dirID = internDirectoryRawBytes(dirRaw) else {
                            return false
                        }

                        return initStr.withUTF8 { initBuf in
                            fullStr.withUTF8 { fullBuf in
                                let sameLower = CompactFolderIndex.utf8Equals(nameBuf, nameLowerBuf)
                                return appendStandardKnownDir(
                                    parentDirID: dirID,
                                    name: nameBuf,
                                    nameLower: nameLowerBuf,
                                    nameLowerEqualsName: sameLower,
                                    extLen: extValid.extLen,
                                    pinyinInitials: initBuf,
                                    pinyinFull: fullBuf,
                                    isDirectory: entry.isDirectory,
                                    isHidden: entry.isHidden,
                                    isDataless: entry.isDataless,
                                    hasRelativePathLower: entry.relativePathLower != nil,
                                    size: entry.size,
                                    modifiedAt: entry.modifiedAt,
                                    isNameASCII: isNameASCII,
                                    isNameLowerASCII: isNameLowerASCII
                                )
                            }
                        }
                    }
                }
            }
        }

        mutating func appendCustomOverride(_ entry: FileEntry) {
            let index = records.count
            var flags: UInt16 = RecordFlag.hasCustomOverride
            if entry.isDirectory { flags |= RecordFlag.isDirectory }
            if entry.isHidden { flags |= RecordFlag.isHidden }
            if entry.isDataless { flags |= RecordFlag.isDataless }
            if entry.relativePathLower != nil { flags |= RecordFlag.hasRelativePathLower }

            records.append(
                CompactRecord(
                    size: entry.size,
                    modifiedAt: entry.modifiedAt,
                    parentDirID: 0,
                    nameOffset: 0,
                    nameLowerOffset: CompactFolderIndex.noSeparateLowerOffset,
                    pinyinIndex: CompactFolderIndex.noPinyinIndex,
                    nameLen: 0,
                    nameLowerLen: 0,
                    extLen: 0,
                    flags: flags
                )
            )
            customOverrides[index] = entry
        }

        consuming func build() -> Base {
            Base(
                basePrefix: basePrefix,
                dirRawArena: Self.shrinkIfBloated(dirRawArena),
                dirLowerArena: Self.shrinkIfBloated(dirLowerArena),
                dirSpans: Self.shrinkIfBloated(dirSpans),
                nameArena: Self.shrinkIfBloated(nameArena),
                nameLowerArena: Self.shrinkIfBloated(nameLowerArena),
                pinyinArena: Self.shrinkIfBloated(pinyinArena),
                pinyinSpans: Self.shrinkIfBloated(pinyinSpans),
                records: Self.shrinkIfBloated(records),
                customOverrides: customOverrides
            )
        }

        private static func shrinkIfBloated<T>(_ array: [T]) -> [T] {
            let count = array.count
            guard count > 0 else { return [] }
            // Avoid keeping up to 2x array doubling slack on multi-MB arenas
            if array.capacity > count + max(1024, count / 8) {
                var tight: [T] = []
                tight.reserveCapacity(count)
                tight.append(contentsOf: array)
                return tight
            }
            return array
        }

        private static func nextPowerOfTwo(_ n: Int) -> Int {
            var v = max(1, n) - 1
            v |= v >> 1
            v |= v >> 2
            v |= v >> 4
            v |= v >> 8
            v |= v >> 16
            v |= v >> 32
            return v + 1
        }
    }

    // MARK: - Low-Level UTF-8 Utilities

    enum ASCIIClass {
        case pureASCIILower
        case pureASCIIHasUpper
        case nonASCII
    }

    @inline(__always)
    static func isAllASCII(_ buf: UnsafeBufferPointer<UInt8>) -> Bool {
        for i in 0..<buf.count {
            if buf[i] >= 0x80 {
                return false
            }
        }
        return true
    }

    @inline(__always)
    static func inspectASCII(_ buf: UnsafeBufferPointer<UInt8>) -> ASCIIClass {
        var hasUpper = false
        for i in 0..<buf.count {
            let b = buf[i]
            if b >= 0x80 {
                return .nonASCII
            }
            if b >= 0x41 && b <= 0x5A {
                hasUpper = true
            }
        }
        return hasUpper ? .pureASCIIHasUpper : .pureASCIILower
    }

    @inline(__always)
    static func lowercaseASCII(_ src: UnsafeBufferPointer<UInt8>, into dst: inout [UInt8]) {
        dst.removeAll(keepingCapacity: true)
        if dst.capacity < src.count {
            dst.reserveCapacity(src.count)
        }
        for i in 0..<src.count {
            let b = src[i]
            dst.append((b >= 0x41 && b <= 0x5A) ? (b &+ 32) : b)
        }
    }

    /// Pure UTF-8 byte version of `DirectoryScanner.pathExtensionLower(from:)`.
    @inline(__always)
    static func pathExtensionByteLength(from nameLowerUTF8: UnsafeBufferPointer<UInt8>) -> Int {
        let count = nameLowerUTF8.count
        guard count >= 3 else { return 0 }
        let dot: UInt8 = 0x2E
        var dotIdx = count - 1
        while dotIdx >= 0 && nameLowerUTF8[dotIdx] != dot {
            dotIdx -= 1
        }
        guard dotIdx > 0, dotIdx + 1 < count else { return 0 }
        var hasNonDotBefore = false
        var i = 0
        while i < dotIdx {
            if nameLowerUTF8[i] != dot {
                hasNonDotBefore = true
                break
            }
            i += 1
        }
        guard hasNonDotBefore else { return 0 }
        return count - (dotIdx + 1)
    }

    /// Splits a relative path UTF-8 buffer on its last `/`.
    /// Returns `valid == false` if a leading `/` would produce an empty parent directory with a slash.
    @inline(__always)
    static func splitRelativeUTF8(
        _ rel: UnsafeBufferPointer<UInt8>
    ) -> (dirRaw: UnsafeBufferPointer<UInt8>, nameRaw: UnsafeBufferPointer<UInt8>, valid: Bool) {
        let count = rel.count
        guard count > 0, let base = rel.baseAddress else {
            let empty = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
            return (empty, empty, false)
        }
        var slashIdx = count - 1
        while slashIdx >= 0 && rel[slashIdx] != 0x2F {
            slashIdx -= 1
        }
        if slashIdx < 0 {
            return (UnsafeBufferPointer(start: nil, count: 0), rel, true)
        }
        if slashIdx == 0 {
            // Leading slash in relative path cannot round-trip with parentDirID == 0
            let empty = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
            return (empty, empty, false)
        }
        let dirRaw = UnsafeBufferPointer(start: base, count: slashIdx)
        let nameLen = count - (slashIdx + 1)
        let nameRaw = nameLen > 0
            ? UnsafeBufferPointer(start: base.advanced(by: slashIdx + 1), count: nameLen)
            : UnsafeBufferPointer(start: nil, count: 0)
        return (dirRaw, nameRaw, true)
    }

    @inline(__always)
    static func utf8Equals(_ a: UnsafeBufferPointer<UInt8>, _ b: UnsafeBufferPointer<UInt8>) -> Bool {
        let count = a.count
        guard count == b.count else { return false }
        if count == 0 { return true }
        guard let aBase = a.baseAddress, let bBase = b.baseAddress else { return false }
        return memcmp(aBase, bBase, count) == 0
    }

    @inline(__always)
    static func utf8HasPrefix(_ haystack: UnsafeBufferPointer<UInt8>, _ prefix: [UInt8]) -> Bool {
        let pCount = prefix.count
        guard haystack.count >= pCount else { return false }
        if pCount == 0 { return true }
        guard let hBase = haystack.baseAddress else { return false }
        return prefix.withUnsafeBufferPointer { pBuf in
            guard let pBase = pBuf.baseAddress else { return false }
            return memcmp(hBase, pBase, pCount) == 0
        }
    }

    @inline(__always)
    static func fnv1a(_ buf: UnsafeBufferPointer<UInt8>) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for i in 0..<buf.count {
            hash ^= UInt64(buf[i])
            hash &*= 1_099_511_628_211
        }
        return hash
    }

    @inline(__always)
    static func fnv1aUpdate(_ hash: inout UInt64, bytes: UnsafeBufferPointer<UInt8>) {
        for i in 0..<bytes.count {
            hash ^= UInt64(bytes[i])
            hash &*= 1_099_511_628_211
        }
    }

    @inline(__always)
    static func fnv1aUpdate(_ hash: inout UInt64, byte: UInt8) {
        hash ^= UInt64(byte)
        hash &*= 1_099_511_628_211
    }

    @inline(__always)
    static func fnv1aUpdate(_ hash: inout UInt64, uint64 value: UInt64) {
        var v = value
        for _ in 0..<8 {
            hash ^= (v & 0xFF)
            hash &*= 1_099_511_628_211
            v >>= 8
        }
    }

    @inline(__always)
    static func fnv1aUpdateCanonicalString(_ hash: inout UInt64, _ value: String) {
        var mutable = value
        let ascii = mutable.withUTF8 { isAllASCII($0) }
        if ascii {
            mutable.withUTF8 { fnv1aUpdate(&hash, bytes: $0) }
        } else {
            var nfc = value.precomposedStringWithCanonicalMapping
            nfc.withUTF8 { fnv1aUpdate(&hash, bytes: $0) }
        }
    }

    @inline(__always)
    static func fnv1aUpdateCanonicalBytes(_ hash: inout UInt64, bytes: UnsafeBufferPointer<UInt8>) {
        if isAllASCII(bytes) {
            fnv1aUpdate(&hash, bytes: bytes)
        } else {
            var nfc = String(decoding: bytes, as: UTF8.self).precomposedStringWithCanonicalMapping
            nfc.withUTF8 { fnv1aUpdate(&hash, bytes: $0) }
        }
    }

    /// Strips `basePrefix` from `path` at the UTF-8 `/` boundary without letting Swift's Character-level
    /// `hasPrefix` / `dropFirst` coalesce a trailing `/` with a following Unicode combining mark (e.g. `/r/\u{0301}dir/`).
    static func stripBasePrefix(
        from path: String,
        basePrefix: String,
        basePrefixUTF8: [UInt8],
        isBasePrefixASCII: Bool
    ) -> String? {
        guard !basePrefixUTF8.isEmpty else { return nil }
        var mutablePath = path
        let exactSuffix: String? = mutablePath.withUTF8 { pathBuf in
            guard pathBuf.count >= basePrefixUTF8.count,
                  utf8HasPrefix(pathBuf, basePrefixUTF8),
                  let basePtr = pathBuf.baseAddress else { return nil }
            let remLen = pathBuf.count - basePrefixUTF8.count
            if remLen == 0 { return "" }
            let remSlice = UnsafeBufferPointer(start: basePtr.advanced(by: basePrefixUTF8.count), count: remLen)
            return String(decoding: remSlice, as: UTF8.self)
        }
        if let exactSuffix {
            return exactSuffix
        }

        // Fallback for canonical equivalence (NFC/NFD or U+212A == "K") when byte prefix differs
        let pathIsASCII = mutablePath.withUTF8 { isAllASCII($0) }
        guard !isBasePrefixASCII || !pathIsASCII else {
            return nil
        }

        if basePrefixUTF8.last == 0x2F {
            let baseSlashCount = basePrefixUTF8.reduce(0) { $0 + ($1 == 0x2F ? 1 : 0) }
            return mutablePath.withUTF8 { pathBuf -> String? in
                guard let basePtr = pathBuf.baseAddress else { return nil }
                var seenSlashes = 0
                var splitIdx = -1
                for i in 0..<pathBuf.count where pathBuf[i] == 0x2F {
                    seenSlashes += 1
                    if seenSlashes == baseSlashCount {
                        splitIdx = i
                        break
                    }
                }
                guard splitIdx >= 0 else { return nil }
                let head = String(
                    decoding: UnsafeBufferPointer(start: basePtr, count: splitIdx + 1),
                    as: UTF8.self
                )
                guard head == basePrefix else { return nil }
                let remLen = pathBuf.count - (splitIdx + 1)
                if remLen == 0 { return "" }
                return String(
                    decoding: UnsafeBufferPointer(start: basePtr.advanced(by: splitIdx + 1), count: remLen),
                    as: UTF8.self
                )
            }
        }

        guard path.hasPrefix(basePrefix) else { return nil }
        return String(path.dropFirst(basePrefix.count))
    }

    /// Combining-mark-safe and Unicode-canonically-equivalent `path.hasPrefix(prefix)`.
    static func pathHasPrefix(_ path: String, prefix: String) -> Bool {
        if prefix.isEmpty { return true }
        if path.utf8.starts(with: prefix.utf8) { return true }
        if prefix.utf8.last == 0x2F {
            let prefixSlashCount = prefix.utf8.reduce(0) { $0 + ($1 == 0x2F ? 1 : 0) }
            var mutPath = path
            return mutPath.withUTF8 { pathBuf in
                guard let basePtr = pathBuf.baseAddress else { return false }
                var seenSlashes = 0
                var splitIdx = -1
                for i in 0..<pathBuf.count where pathBuf[i] == 0x2F {
                    seenSlashes += 1
                    if seenSlashes == prefixSlashCount {
                        splitIdx = i
                        break
                    }
                }
                guard splitIdx >= 0 else { return false }
                let head = String(
                    decoding: UnsafeBufferPointer(start: basePtr, count: splitIdx + 1),
                    as: UTF8.self
                )
                return head == prefix
            }
        }
        return path.hasPrefix(prefix)
    }

    /// Checks whether relative directory `dirRaw` equals `exactDir` or is a descendant of `exactDir + "/"`,
    /// preserving combining marks at segment boundaries and Unicode canonical equivalence.
    static func dirRawMatchesSlashRelPrefix(
        dirRaw: UnsafeBufferPointer<UInt8>,
        exactDir: String,
        relSlashCount: Int
    ) -> Bool {
        guard !dirRaw.isEmpty, let basePtr = dirRaw.baseAddress else { return false }
        var seenSlashes = 0
        var splitIdx = -1
        for i in 0..<dirRaw.count where dirRaw[i] == 0x2F {
            seenSlashes += 1
            if seenSlashes == relSlashCount {
                splitIdx = i
                break
            }
        }
        if splitIdx >= 0 {
            let head = String(
                decoding: UnsafeBufferPointer(start: basePtr, count: splitIdx),
                as: UTF8.self
            )
            return head == exactDir
        }
        if seenSlashes == relSlashCount - 1 {
            return String(decoding: dirRaw, as: UTF8.self) == exactDir
        }
        return false
    }

    @inline(__always)
    static func combineDirAndNameHash(dirID: UInt32, nameHash: UInt64) -> UInt64 {
        var h = nameHash
        h ^= UInt64(dirID) &* 0x9E37_79B9_7F4A_7C15
        h ^= h >> 30
        h &*= 0xBF58_476D_1CE4_E5B9
        return h
    }
}

/// Fast zero-allocation UTF-8 extension matcher for `SearchScorer` and `FileIndexEngine.searchContent`.
struct UTF8ExtensionSet: Sendable {
    private let sortedByteArrays: [[UInt8]]
    private let minLength: Int
    private let maxLength: Int
    private let fallbackSet: Set<String>

    var isEmpty: Bool { sortedByteArrays.isEmpty }

    init(_ extensions: Set<String>) {
        if extensions.isEmpty {
            self.sortedByteArrays = []
            self.minLength = 0
            self.maxLength = 0
            self.fallbackSet = []
            return
        }
        var arrays: [[UInt8]] = []
        arrays.reserveCapacity(extensions.count)
        var minLen = Int.max
        var maxLen = 0
        for ext in extensions {
            let bytes = Array(ext.utf8)
            minLen = min(minLen, bytes.count)
            maxLen = max(maxLen, bytes.count)
            arrays.append(bytes)
        }
        self.sortedByteArrays = arrays
        self.minLength = minLen
        self.maxLength = maxLen
        self.fallbackSet = extensions
    }

    @inline(__always)
    func contains(_ extUTF8: UnsafeBufferPointer<UInt8>) -> Bool {
        let count = extUTF8.count
        if count < minLength || count > maxLength {
            return false
        }
        if sortedByteArrays.count <= 16 {
            guard let extBase = extUTF8.baseAddress else {
                return count == 0 && sortedByteArrays.contains(where: \.isEmpty)
            }
            for candidate in sortedByteArrays {
                if candidate.count == count {
                    let equal = candidate.withUnsafeBufferPointer { cBuf -> Bool in
                        guard let cBase = cBuf.baseAddress else { return count == 0 }
                        return memcmp(extBase, cBase, count) == 0
                    }
                    if equal { return true }
                }
            }
            return false
        }
        let decoded = String(decoding: extUTF8, as: UTF8.self)
        return fallbackSet.contains(decoded)
    }
}
