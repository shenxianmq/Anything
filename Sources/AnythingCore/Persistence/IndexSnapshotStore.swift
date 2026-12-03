import Foundation

public struct IndexSnapshot: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public var folders: [IndexedFolder]
    public var exclusions: ExclusionRules
    public var entriesByFolder: [String: [FileEntry]]
    public var savedAt: Date

    public var entries: [FileEntry] {
        var seenIDs: Set<String> = []
        var flat: [FileEntry] = []
        var visitedFolders: Set<String> = []

        for folder in folders {
            visitedFolders.insert(folder.path)
            guard let bucket = entriesByFolder[folder.path] else { continue }
            for entry in bucket where seenIDs.insert(entry.id).inserted {
                flat.append(entry)
            }
        }

        for folderPath in entriesByFolder.keys.sorted() where !visitedFolders.contains(folderPath) {
            guard let bucket = entriesByFolder[folderPath] else { continue }
            for entry in bucket where seenIDs.insert(entry.id).inserted {
                flat.append(entry)
            }
        }

        return flat
    }

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        folders: [IndexedFolder] = [],
        exclusions: ExclusionRules = ExclusionRules(),
        entriesByFolder: [String: [FileEntry]] = [:],
        savedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.folders = folders
        self.exclusions = exclusions
        self.entriesByFolder = entriesByFolder
        self.savedAt = savedAt
    }
}

struct CompactIndexSnapshot: Sendable {
    var schemaVersion: Int
    var folders: [IndexedFolder]
    var exclusions: ExclusionRules
    var bucketsByFolder: [String: CompactFolderIndex]
    var savedAt: Date

    init(
        schemaVersion: Int = IndexSnapshot.currentSchemaVersion,
        folders: [IndexedFolder] = [],
        exclusions: ExclusionRules = ExclusionRules(),
        bucketsByFolder: [String: CompactFolderIndex] = [:],
        savedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.folders = folders
        self.exclusions = exclusions
        self.bucketsByFolder = bucketsByFolder
        self.savedAt = savedAt
    }
}

public final class IndexSnapshotStore: Sendable {
    public static let environmentPathKey = "ANYTHING_INDEX_SNAPSHOT_PATH"

    private static let binaryMagic: [UInt8] = [0x42, 0x46, 0x53, 0x42] // "BFSB"
    private static let binaryFormatVersion: UInt32 = 1
    private static let headerSize = 12

    private enum BinaryError: Error {
        case truncatedHeader
        case unsupportedFormatVersion(UInt32)
        case truncatedData
        case invalidVarInt
        case invalidUTF8
        case trailingData
    }

    private enum EntryFlag {
        static let isDirectory: UInt16 = 1 << 0
        static let isHidden: UInt16 = 1 << 1
        static let isDataless: UInt16 = 1 << 2
        static let isFullPath: UInt16 = 1 << 3
        static let hasCustomName: UInt16 = 1 << 4
        static let hasCustomNameLower: UInt16 = 1 << 5
        static let hasCustomExtLower: UInt16 = 1 << 6
        static let hasRelativePathLower: UInt16 = 1 << 7
        static let hasCustomRelativePathLower: UInt16 = 1 << 8
        static let hasPinyinInitials: UInt16 = 1 << 9
        static let hasPinyinFull: UInt16 = 1 << 10
        static let hasNonZeroSize: UInt16 = 1 << 11
        static let hasNonZeroModifiedAt: UInt16 = 1 << 12
    }

    public let fileURL: URL
    private let lock = NSLock()

    public init(snapshotURL: URL? = nil) {
        self.fileURL = AppSupportPaths.resolveFileURL(
            explicitURL: snapshotURL,
            environmentKey: Self.environmentPathKey,
            defaultFilename: "index-snapshot.json"
        )
    }

    public func load() throws -> IndexSnapshot? {
        try lock.withLock {
            try autoreleasepool {
                guard FileManager.default.fileExists(atPath: fileURL.path) else {
                    return nil
                }
                let data = try Data(contentsOf: fileURL)
                if Self.hasBinaryMagic(data) {
                    return try Self.decodeBinary(data)
                }

                let decoder = JSONDecoder()
                let snapshot = try decoder.decode(IndexSnapshot.self, from: data)
                guard snapshot.schemaVersion == IndexSnapshot.currentSchemaVersion else {
                    return nil
                }
                return snapshot
            }
        }
    }

    public func save(_ snapshot: IndexSnapshot) throws {
        try lock.withLock {
            try autoreleasepool {
                let directory = fileURL.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

                let data = try Self.encodeBinary(snapshot)
                try data.write(to: fileURL, options: [.atomic])
            }
        }
    }

    func loadCompact() throws -> CompactIndexSnapshot? {
        try lock.withLock {
            try autoreleasepool {
                guard FileManager.default.fileExists(atPath: fileURL.path) else {
                    return nil
                }
                let data = try Data(contentsOf: fileURL)
                if Self.hasBinaryMagic(data) {
                    return try Self.decodeBinaryCompact(data)
                }

                // Legacy JSON v2 fallback
                let decoder = JSONDecoder()
                let snapshot = try decoder.decode(IndexSnapshot.self, from: data)
                guard snapshot.schemaVersion == IndexSnapshot.currentSchemaVersion else {
                    return nil
                }
                var compactBuckets: [String: CompactFolderIndex] = [:]
                compactBuckets.reserveCapacity(snapshot.entriesByFolder.count)
                for (folderPath, entries) in snapshot.entriesByFolder {
                    let defaultPrefix = Self.prefixForFolder(folderPath)
                    let basePrefix = Self.resolveBucketBasePrefix(
                        folderPath: folderPath,
                        defaultPrefix: defaultPrefix,
                        entries: entries
                    )
                    compactBuckets[folderPath] = CompactFolderIndex.fromEntries(entries, basePrefix: basePrefix)
                }
                return CompactIndexSnapshot(
                    schemaVersion: snapshot.schemaVersion,
                    folders: snapshot.folders,
                    exclusions: snapshot.exclusions,
                    bucketsByFolder: compactBuckets,
                    savedAt: snapshot.savedAt
                )
            }
        }
    }

    func saveCompact(_ snapshot: CompactIndexSnapshot) throws {
        try lock.withLock {
            try autoreleasepool {
                let directory = fileURL.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

                let data = try Self.encodeBinaryCompact(snapshot)
                try data.write(to: fileURL, options: [.atomic])
            }
        }
    }

    public static func defaultFileURL() -> URL {
        AppSupportPaths.defaultFileURL(filename: "index-snapshot.json")
    }

    // MARK: - Binary Codec

    private static func hasBinaryMagic(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        return data[data.startIndex] == binaryMagic[0]
            && data[data.startIndex + 1] == binaryMagic[1]
            && data[data.startIndex + 2] == binaryMagic[2]
            && data[data.startIndex + 3] == binaryMagic[3]
    }

    /// Compresses `[UInt8]` directly using LZFSE without duplicating into a temporary `Data`.
    private static func compressLZFSE(bytes: inout [UInt8]) throws -> Data {
        if bytes.isEmpty {
            return try (Data() as NSData).compressed(using: .lzfse) as Data
        }
        return try bytes.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress else {
                return try (Data() as NSData).compressed(using: .lzfse) as Data
            }
            let noCopy = NSData(bytesNoCopy: base, length: rawBuf.count, freeWhenDone: false)
            return try noCopy.compressed(using: .lzfse) as Data
        }
    }

    /// Decompresses LZFSE payload starting at `payloadOffset` without copying the compressed slice.
    private static func decompressLZFSE(data: Data, payloadOffset: Int) throws -> Data {
        let payloadLength = data.count - payloadOffset
        guard payloadLength > 0 else {
            return try (Data() as NSData).decompressed(using: .lzfse) as Data
        }
        return try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else {
                throw BinaryError.truncatedData
            }
            let payloadPtr = UnsafeMutableRawPointer(mutating: base.advanced(by: payloadOffset))
            let noCopy = NSData(bytesNoCopy: payloadPtr, length: payloadLength, freeWhenDone: false)
            return try noCopy.decompressed(using: .lzfse) as Data
        }
    }

    private static func wrapBinaryEnvelope(schemaVersion: Int, compressedPayload: Data) -> Data {
        var output = Data(capacity: headerSize + compressedPayload.count)
        output.append(contentsOf: binaryMagic)
        var formatVerLE = binaryFormatVersion.littleEndian
        withUnsafeBytes(of: &formatVerLE) { output.append(contentsOf: $0) }
        var schemaVerLE = UInt32(bitPattern: Int32(clamping: schemaVersion)).littleEndian
        withUnsafeBytes(of: &schemaVerLE) { output.append(contentsOf: $0) }
        output.append(compressedPayload)
        return output
    }

    private static func writeHeaderMetadata(
        savedAt: Date,
        folders: [IndexedFolder],
        exclusions: ExclusionRules,
        into writer: inout BinaryWriter
    ) {
        writer.writeUInt64LE(savedAt.timeIntervalSinceReferenceDate.bitPattern)

        writer.writeVarInt(UInt64(folders.count))
        for folder in folders {
            writer.writeUUID(folder.id)
            writer.writeString(folder.path)
            writer.writeString(folder.displayName)
            writer.writeUInt64LE(folder.addedAt.timeIntervalSinceReferenceDate.bitPattern)
        }

        writer.writeStringArray(exclusions.excludedFolders)
        writer.writeStringArray(exclusions.excludedFilenames)
        writer.writeStringArray(exclusions.excludedKeywords)
    }

    private static func writeEntry(
        _ entry: FileEntry,
        basePrefix: String,
        into writer: inout BinaryWriter
    ) {
        var flags: UInt16 = 0
        if entry.isDirectory { flags |= EntryFlag.isDirectory }
        if entry.isHidden { flags |= EntryFlag.isHidden }
        if entry.isDataless { flags |= EntryFlag.isDataless }

        let storedPath: String
        let isRelative: Bool
        if !basePrefix.isEmpty,
           entry.path.hasPrefix(basePrefix),
           entry.path.utf8.count > basePrefix.utf8.count {
            storedPath = String(entry.path.dropFirst(basePrefix.count))
            isRelative = true
        } else {
            storedPath = entry.path
            isRelative = false
            flags |= EntryFlag.isFullPath
        }

        let derivedName = Self.lastPathSegment(of: storedPath)
        let storeCustomName = (entry.name != derivedName)
        if storeCustomName { flags |= EntryFlag.hasCustomName }

        let derivedNameLower = StringNormalization.precomposedLower(entry.name)
        let storeCustomNameLower = (entry.nameLower != derivedNameLower)
        if storeCustomNameLower { flags |= EntryFlag.hasCustomNameLower }

        let derivedExtLower = entry.isDirectory ? "" : DirectoryScanner.pathExtensionLower(from: entry.nameLower)
        let storeCustomExtLower = !entry.extLower.utf8.elementsEqual(derivedExtLower.utf8)
        if storeCustomExtLower { flags |= EntryFlag.hasCustomExtLower }

        var storeCustomRelLower = false
        if let relLower = entry.relativePathLower {
            flags |= EntryFlag.hasRelativePathLower
            if !isRelative || relLower != StringNormalization.precomposedLower(storedPath) {
                flags |= EntryFlag.hasCustomRelativePathLower
                storeCustomRelLower = true
            }
        }

        if !entry.pinyinInitials.isEmpty { flags |= EntryFlag.hasPinyinInitials }
        if !entry.pinyinFull.isEmpty { flags |= EntryFlag.hasPinyinFull }
        if entry.size != 0 { flags |= EntryFlag.hasNonZeroSize }
        if entry.modifiedAt.bitPattern != 0 { flags |= EntryFlag.hasNonZeroModifiedAt }

        writer.writeUInt16LE(flags)
        writer.writeString(storedPath)
        if storeCustomName { writer.writeString(entry.name) }
        if storeCustomNameLower { writer.writeString(entry.nameLower) }
        if storeCustomExtLower { writer.writeString(entry.extLower) }
        if storeCustomRelLower, let relLower = entry.relativePathLower {
            writer.writeString(relLower)
        }
        if !entry.pinyinInitials.isEmpty { writer.writeString(entry.pinyinInitials) }
        if !entry.pinyinFull.isEmpty { writer.writeString(entry.pinyinFull) }
        if entry.size != 0 { writer.writeVarInt(entry.size) }
        if entry.modifiedAt.bitPattern != 0 { writer.writeUInt64LE(entry.modifiedAt.bitPattern) }
    }

    private static func encodeBinary(_ snapshot: IndexSnapshot) throws -> Data {
        let totalEntries = snapshot.entriesByFolder.values.reduce(0) { $0 + $1.count }
        var writer = BinaryWriter(initialCapacity: max(256, totalEntries * 48 + 256))

        writeHeaderMetadata(
            savedAt: snapshot.savedAt,
            folders: snapshot.folders,
            exclusions: snapshot.exclusions,
            into: &writer
        )

        let sortedFolderKeys = snapshot.entriesByFolder.keys.sorted()
        writer.writeVarInt(UInt64(sortedFolderKeys.count))

        for folderPath in sortedFolderKeys {
            let entries = snapshot.entriesByFolder[folderPath] ?? []
            writer.writeString(folderPath)

            let defaultPrefix = Self.prefixForFolder(folderPath)
            let basePrefix = Self.resolveBucketBasePrefix(
                folderPath: folderPath,
                defaultPrefix: defaultPrefix,
                entries: entries
            )
            if basePrefix == defaultPrefix {
                writer.writeString("")
            } else {
                writer.writeString(basePrefix)
            }

            writer.writeVarInt(UInt64(entries.count))
            for entry in entries {
                writeEntry(entry, basePrefix: basePrefix, into: &writer)
            }
        }

        let compressedPayload = try compressLZFSE(bytes: &writer.bytes)
        return wrapBinaryEnvelope(schemaVersion: snapshot.schemaVersion, compressedPayload: compressedPayload)
    }

    private static func encodeBinaryCompact(_ snapshot: CompactIndexSnapshot) throws -> Data {
        let totalEntries = snapshot.bucketsByFolder.values.reduce(0) { $0 + $1.liveCount }
        var writer = BinaryWriter(initialCapacity: max(256, totalEntries * 48 + 256))

        writeHeaderMetadata(
            savedAt: snapshot.savedAt,
            folders: snapshot.folders,
            exclusions: snapshot.exclusions,
            into: &writer
        )

        let sortedFolderKeys = snapshot.bucketsByFolder.keys.sorted()
        writer.writeVarInt(UInt64(sortedFolderKeys.count))

        for folderPath in sortedFolderKeys {
            let bucket = snapshot.bucketsByFolder[folderPath] ?? CompactFolderIndex.empty()
            writer.writeString(folderPath)

            let defaultPrefix = Self.prefixForFolder(folderPath)
            let basePrefix: String
            if !bucket.base.basePrefix.isEmpty {
                basePrefix = bucket.base.basePrefix
            } else if !bucket.upsertedByPath.isEmpty {
                basePrefix = Self.resolveBucketBasePrefix(
                    folderPath: folderPath,
                    defaultPrefix: defaultPrefix,
                    entries: Array(bucket.upsertedByPath.values)
                )
            } else {
                basePrefix = defaultPrefix
            }

            if basePrefix == defaultPrefix {
                writer.writeString("")
            } else {
                writer.writeString(basePrefix)
            }

            writer.writeVarInt(UInt64(bucket.liveCount))

            let base = bucket.base
            let records = base.records
            let deleted = bucket.deletedBaseIndices
            let hasDeletions = !deleted.isEmpty

            for idx in 0..<records.count {
                if hasDeletions && deleted.contains(idx) {
                    continue
                }
                let rec = records[idx]
                if rec.hasCustomOverride, let custom = base.customOverrides[idx] {
                    writeEntry(custom, basePrefix: basePrefix, into: &writer)
                    continue
                }

                // Standard record: all 5 custom invariants hold by construction; write raw UTF-8 bytes directly.
                // Exception: if parentDirID != 0 and name begins with a non-ASCII byte (potentially a Unicode
                // combining mark), legacy `lastPathSegment(of:)` uses Character-level "/" search which can
                // coalesce "/" + combining mark. Check and emit `hasCustomName` only when needed.
                var storeCustomName = false
                if rec.parentDirID != 0 && rec.nameLen > 0 && base.nameArena[Int(rec.nameOffset)] >= 0x80 {
                    let nameStr = base.withNameBytes(record: rec) { String(decoding: $0, as: UTF8.self) }
                    let dirStr = base.withDirRawBytes(id: rec.parentDirID) { String(decoding: $0, as: UTF8.self) }
                    let storedPath = dirStr + "/" + nameStr
                    if Self.lastPathSegment(of: storedPath) != nameStr {
                        storeCustomName = true
                    }
                }

                var flags: UInt16 = 0
                if rec.isDirectory { flags |= EntryFlag.isDirectory }
                if rec.isHidden { flags |= EntryFlag.isHidden }
                if rec.isDataless { flags |= EntryFlag.isDataless }
                if storeCustomName { flags |= EntryFlag.hasCustomName }
                if rec.hasRelativePathLower { flags |= EntryFlag.hasRelativePathLower }

                let hasPinyin = (rec.pinyinIndex != CompactFolderIndex.noPinyinIndex)
                var hasInit = false
                var hasFull = false
                if hasPinyin {
                    let pSpan = base.pinyinSpans[Int(rec.pinyinIndex)]
                    hasInit = pSpan.initLen > 0
                    hasFull = pSpan.fullLen > 0
                    if hasInit { flags |= EntryFlag.hasPinyinInitials }
                    if hasFull { flags |= EntryFlag.hasPinyinFull }
                }
                if rec.size != 0 { flags |= EntryFlag.hasNonZeroSize }
                if rec.modifiedAt.bitPattern != 0 { flags |= EntryFlag.hasNonZeroModifiedAt }

                writer.writeUInt16LE(flags)

                if rec.parentDirID == 0 {
                    base.withNameBytes(record: rec) { nameBuf in
                        writer.writeBytes(nameBuf)
                    }
                } else {
                    base.withDirRawBytes(id: rec.parentDirID) { dirBuf in
                        base.withNameBytes(record: rec) { nameBuf in
                            writer.writeJoinedPathBytes(dirRaw: dirBuf, name: nameBuf)
                        }
                    }
                }

                if storeCustomName {
                    base.withNameBytes(record: rec) { nameBuf in
                        writer.writeBytes(nameBuf)
                    }
                }

                if hasPinyin {
                    base.withPinyinBytes(record: rec) { initBuf, fullBuf in
                        if hasInit { writer.writeBytes(initBuf) }
                        if hasFull { writer.writeBytes(fullBuf) }
                    }
                }
                if rec.size != 0 { writer.writeVarInt(rec.size) }
                if rec.modifiedAt.bitPattern != 0 { writer.writeUInt64LE(rec.modifiedAt.bitPattern) }
            }

            if !bucket.upsertedByPath.isEmpty {
                for entry in bucket.upsertedByPath.values {
                    writeEntry(entry, basePrefix: basePrefix, into: &writer)
                }
            }
        }

        let compressedPayload = try compressLZFSE(bytes: &writer.bytes)
        return wrapBinaryEnvelope(schemaVersion: snapshot.schemaVersion, compressedPayload: compressedPayload)
    }

    private static func decodeBinary(_ data: Data) throws -> IndexSnapshot? {
        guard data.count >= headerSize else {
            throw BinaryError.truncatedHeader
        }

        let formatVersion = readUInt32LE(in: data, offset: 4)
        guard formatVersion == binaryFormatVersion else {
            throw BinaryError.unsupportedFormatVersion(formatVersion)
        }

        let rawSchemaBits = readUInt32LE(in: data, offset: 8)
        let schemaVersion = Int(Int32(bitPattern: rawSchemaBits))
        guard schemaVersion == IndexSnapshot.currentSchemaVersion else {
            return nil
        }

        let uncompressedData = try decompressLZFSE(data: data, payloadOffset: headerSize)

        return try uncompressedData.withUnsafeBytes { rawBuffer in
            let byteBuffer = rawBuffer.bindMemory(to: UInt8.self)
            var reader = BinaryReader(buffer: byteBuffer)

            let savedAtBits = try reader.readUInt64LE()
            let savedAt = Date(timeIntervalSinceReferenceDate: Double(bitPattern: savedAtBits))

            let folderCount = try reader.readCount()
            var folders: [IndexedFolder] = []
            folders.reserveCapacity(folderCount)
            for _ in 0..<folderCount {
                let id = try reader.readUUID()
                let path = try reader.readString()
                let displayName = try reader.readString()
                let addedAtBits = try reader.readUInt64LE()
                let addedAt = Date(timeIntervalSinceReferenceDate: Double(bitPattern: addedAtBits))
                folders.append(
                    IndexedFolder(
                        id: id,
                        path: path,
                        displayName: displayName,
                        addedAt: addedAt
                    )
                )
            }

            let excludedFolders = try reader.readStringArray()
            let excludedFilenames = try reader.readStringArray()
            let excludedKeywords = try reader.readStringArray()
            let exclusions = ExclusionRules(
                excludedFolders: excludedFolders,
                excludedFilenames: excludedFilenames,
                excludedKeywords: excludedKeywords
            )

            let bucketCount = try reader.readCount()
            var entriesByFolder: [String: [FileEntry]] = [:]
            entriesByFolder.reserveCapacity(bucketCount)

            for _ in 0..<bucketCount {
                let folderPath = try reader.readString()
                let customBasePrefix = try reader.readString()
                let basePrefix = customBasePrefix.isEmpty ? Self.prefixForFolder(folderPath) : customBasePrefix

                let entryCount = try reader.readCount()
                var entries: [FileEntry] = []
                entries.reserveCapacity(entryCount)

                for _ in 0..<entryCount {
                    let flags = try reader.readUInt16LE()
                    let isDirectory = (flags & EntryFlag.isDirectory) != 0
                    let isHidden = (flags & EntryFlag.isHidden) != 0
                    let isDataless = (flags & EntryFlag.isDataless) != 0
                    let isFullPath = (flags & EntryFlag.isFullPath) != 0

                    let storedPath = try reader.readString()
                    let fullPath = isFullPath ? storedPath : (basePrefix + storedPath)

                    let name: String
                    if (flags & EntryFlag.hasCustomName) != 0 {
                        name = try reader.readString()
                    } else {
                        name = Self.lastPathSegment(of: storedPath)
                    }

                    let nameLower: String
                    if (flags & EntryFlag.hasCustomNameLower) != 0 {
                        nameLower = try reader.readString()
                    } else {
                        nameLower = StringNormalization.precomposedLower(name)
                    }

                    let extLower: String
                    if (flags & EntryFlag.hasCustomExtLower) != 0 {
                        extLower = try reader.readString()
                    } else {
                        extLower = isDirectory ? "" : DirectoryScanner.pathExtensionLower(from: nameLower)
                    }

                    let relativePathLower: String?
                    if (flags & EntryFlag.hasRelativePathLower) != 0 {
                        if (flags & EntryFlag.hasCustomRelativePathLower) != 0 {
                            relativePathLower = try reader.readString()
                        } else {
                            relativePathLower = StringNormalization.precomposedLower(storedPath)
                        }
                    } else {
                        relativePathLower = nil
                    }

                    let pinyinInitials: String = (flags & EntryFlag.hasPinyinInitials) != 0
                        ? try reader.readString()
                        : ""
                    let pinyinFull: String = (flags & EntryFlag.hasPinyinFull) != 0
                        ? try reader.readString()
                        : ""
                    let size: UInt64 = (flags & EntryFlag.hasNonZeroSize) != 0
                        ? try reader.readVarInt()
                        : 0
                    let modifiedAt: TimeInterval = (flags & EntryFlag.hasNonZeroModifiedAt) != 0
                        ? Double(bitPattern: try reader.readUInt64LE())
                        : 0

                    entries.append(
                        FileEntry(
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
                            relativePathLower: relativePathLower
                        )
                    )
                }

                entriesByFolder[folderPath] = entries
            }

            guard reader.isAtEnd else {
                throw BinaryError.trailingData
            }

            return IndexSnapshot(
                schemaVersion: schemaVersion,
                folders: folders,
                exclusions: exclusions,
                entriesByFolder: entriesByFolder,
                savedAt: savedAt
            )
        }
    }

    private static func decodeBinaryCompact(_ data: Data) throws -> CompactIndexSnapshot? {
        guard data.count >= headerSize else {
            throw BinaryError.truncatedHeader
        }

        let formatVersion = readUInt32LE(in: data, offset: 4)
        guard formatVersion == binaryFormatVersion else {
            throw BinaryError.unsupportedFormatVersion(formatVersion)
        }

        let rawSchemaBits = readUInt32LE(in: data, offset: 8)
        let schemaVersion = Int(Int32(bitPattern: rawSchemaBits))
        guard schemaVersion == IndexSnapshot.currentSchemaVersion else {
            return nil
        }

        let uncompressedData = try decompressLZFSE(data: data, payloadOffset: headerSize)

        return try uncompressedData.withUnsafeBytes { rawBuffer in
            let byteBuffer = rawBuffer.bindMemory(to: UInt8.self)
            var reader = BinaryReader(buffer: byteBuffer)

            let savedAtBits = try reader.readUInt64LE()
            let savedAt = Date(timeIntervalSinceReferenceDate: Double(bitPattern: savedAtBits))

            let folderCount = try reader.readCount()
            var folders: [IndexedFolder] = []
            folders.reserveCapacity(folderCount)
            for _ in 0..<folderCount {
                let id = try reader.readUUID()
                let path = try reader.readString()
                let displayName = try reader.readString()
                let addedAtBits = try reader.readUInt64LE()
                let addedAt = Date(timeIntervalSinceReferenceDate: Double(bitPattern: addedAtBits))
                folders.append(
                    IndexedFolder(
                        id: id,
                        path: path,
                        displayName: displayName,
                        addedAt: addedAt
                    )
                )
            }

            let excludedFolders = try reader.readStringArray()
            let excludedFilenames = try reader.readStringArray()
            let excludedKeywords = try reader.readStringArray()
            let exclusions = ExclusionRules(
                excludedFolders: excludedFolders,
                excludedFilenames: excludedFilenames,
                excludedKeywords: excludedKeywords
            )

            let bucketCount = try reader.readCount()
            var bucketsByFolder: [String: CompactFolderIndex] = [:]
            bucketsByFolder.reserveCapacity(bucketCount)

            let customFlagsMask: UInt16 = EntryFlag.isFullPath
                | EntryFlag.hasCustomName
                | EntryFlag.hasCustomNameLower
                | EntryFlag.hasCustomExtLower
                | EntryFlag.hasCustomRelativePathLower
            var lowerScratch: [UInt8] = []
            lowerScratch.reserveCapacity(256)
            let emptyBuf = UnsafeBufferPointer<UInt8>(start: nil, count: 0)

            for _ in 0..<bucketCount {
                let folderPath = try reader.readString()
                let customBasePrefix = try reader.readString()
                let basePrefix = customBasePrefix.isEmpty ? Self.prefixForFolder(folderPath) : customBasePrefix

                let entryCount = try reader.readCount()
                var builder = CompactFolderIndex.Builder(basePrefix: basePrefix, expectedCount: entryCount)

                for _ in 0..<entryCount {
                    let flags = try reader.readUInt16LE()
                    let isDirectory = (flags & EntryFlag.isDirectory) != 0
                    let isHidden = (flags & EntryFlag.isHidden) != 0
                    let isDataless = (flags & EntryFlag.isDataless) != 0
                    let hasRelativePathLower = (flags & EntryFlag.hasRelativePathLower) != 0

                    if (flags & customFlagsMask) == 0 && !basePrefix.isEmpty {
                        // Fast path: stream raw UTF-8 slices directly into CompactFolderIndex.Builder (zero FileEntry / path Strings)
                        let storedPathSlice = try reader.readValidatedUTF8Slice()
                        let initSlice: UnsafeBufferPointer<UInt8> = (flags & EntryFlag.hasPinyinInitials) != 0
                            ? try reader.readValidatedUTF8Slice()
                            : emptyBuf
                        let fullSlice: UnsafeBufferPointer<UInt8> = (flags & EntryFlag.hasPinyinFull) != 0
                            ? try reader.readValidatedUTF8Slice()
                            : emptyBuf
                        let size: UInt64 = (flags & EntryFlag.hasNonZeroSize) != 0
                            ? try reader.readVarInt()
                            : 0
                        let modifiedAt: TimeInterval = (flags & EntryFlag.hasNonZeroModifiedAt) != 0
                            ? Double(bitPattern: try reader.readUInt64LE())
                            : 0

                        let (dirRaw, nameRaw, validSplit) = CompactFolderIndex.splitRelativeUTF8(storedPathSlice)
                        if validSplit,
                           let dirID = builder.internDirectoryRawBytes(dirRaw),
                           nameRaw.count <= Int(UInt16.max),
                           initSlice.count <= Int(UInt16.max),
                           fullSlice.count <= Int(UInt16.max) {
                            let asciiState = CompactFolderIndex.inspectASCII(nameRaw)
                            let appended: Bool
                            if asciiState == .pureASCIILower {
                                let extLen: UInt16 = isDirectory
                                    ? 0
                                    : UInt16(CompactFolderIndex.pathExtensionByteLength(from: nameRaw))
                                appended = builder.appendStandardKnownDir(
                                    parentDirID: dirID,
                                    name: nameRaw,
                                    nameLower: nameRaw,
                                    nameLowerEqualsName: true,
                                    extLen: extLen,
                                    pinyinInitials: initSlice,
                                    pinyinFull: fullSlice,
                                    isDirectory: isDirectory,
                                    isHidden: isHidden,
                                    isDataless: isDataless,
                                    hasRelativePathLower: hasRelativePathLower,
                                    size: size,
                                    modifiedAt: modifiedAt,
                                    isNameASCII: true,
                                    isNameLowerASCII: true
                                )
                            } else if asciiState == .pureASCIIHasUpper {
                                CompactFolderIndex.lowercaseASCII(nameRaw, into: &lowerScratch)
                                appended = lowerScratch.withUnsafeBufferPointer { lowerBuf in
                                    let extLen: UInt16 = isDirectory
                                        ? 0
                                        : UInt16(CompactFolderIndex.pathExtensionByteLength(from: lowerBuf))
                                    return builder.appendStandardKnownDir(
                                        parentDirID: dirID,
                                        name: nameRaw,
                                        nameLower: lowerBuf,
                                        nameLowerEqualsName: false,
                                        extLen: extLen,
                                        pinyinInitials: initSlice,
                                        pinyinFull: fullSlice,
                                        isDirectory: isDirectory,
                                        isHidden: isHidden,
                                        isDataless: isDataless,
                                        hasRelativePathLower: hasRelativePathLower,
                                        size: size,
                                        modifiedAt: modifiedAt,
                                        isNameASCII: true,
                                        isNameLowerASCII: true
                                    )
                                }
                            } else {
                                let nameStr = String(decoding: nameRaw, as: UTF8.self)
                                var nameLowerStr = StringNormalization.precomposedLower(nameStr)
                                appended = nameLowerStr.withUTF8 { lowerBuf in
                                    guard lowerBuf.count <= Int(UInt16.max) else { return false }
                                    let extLen: UInt16 = isDirectory
                                        ? 0
                                        : UInt16(CompactFolderIndex.pathExtensionByteLength(from: lowerBuf))
                                    let sameLower = CompactFolderIndex.utf8Equals(nameRaw, lowerBuf)
                                    return builder.appendStandardKnownDir(
                                        parentDirID: dirID,
                                        name: nameRaw,
                                        nameLower: lowerBuf,
                                        nameLowerEqualsName: sameLower,
                                        extLen: extLen,
                                        pinyinInitials: initSlice,
                                        pinyinFull: fullSlice,
                                        isDirectory: isDirectory,
                                        isHidden: isHidden,
                                        isDataless: isDataless,
                                        hasRelativePathLower: hasRelativePathLower,
                                        size: size,
                                        modifiedAt: modifiedAt,
                                        isNameASCII: false,
                                        isNameLowerASCII: CompactFolderIndex.isAllASCII(lowerBuf)
                                    )
                                }
                            }

                            if appended {
                                continue
                            }
                        }

                        // Fallback to custom override if split invalid or length overflow
                        let storedPath = String(decoding: storedPathSlice, as: UTF8.self)
                        let fullPath = basePrefix + storedPath
                        let name = Self.lastPathSegment(of: storedPath)
                        let nameLower = StringNormalization.precomposedLower(name)
                        let extLower = isDirectory ? "" : DirectoryScanner.pathExtensionLower(from: nameLower)
                        let relativePathLower: String? = hasRelativePathLower
                            ? StringNormalization.precomposedLower(storedPath)
                            : nil
                        let pinyinInitials = initSlice.isEmpty ? "" : String(decoding: initSlice, as: UTF8.self)
                        let pinyinFull = fullSlice.isEmpty ? "" : String(decoding: fullSlice, as: UTF8.self)
                        builder.appendCustomOverride(
                            FileEntry(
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
                                relativePathLower: relativePathLower
                            )
                        )
                        continue
                    }

                    // Custom-flag path: decode full FileEntry identically to decodeBinary
                    let isFullPath = (flags & EntryFlag.isFullPath) != 0
                    let storedPath = try reader.readString()
                    let fullPath = isFullPath ? storedPath : (basePrefix + storedPath)

                    let name: String = (flags & EntryFlag.hasCustomName) != 0
                        ? try reader.readString()
                        : Self.lastPathSegment(of: storedPath)
                    let nameLower: String = (flags & EntryFlag.hasCustomNameLower) != 0
                        ? try reader.readString()
                        : StringNormalization.precomposedLower(name)
                    let extLower: String = (flags & EntryFlag.hasCustomExtLower) != 0
                        ? try reader.readString()
                        : (isDirectory ? "" : DirectoryScanner.pathExtensionLower(from: nameLower))

                    let relativePathLower: String?
                    if hasRelativePathLower {
                        if (flags & EntryFlag.hasCustomRelativePathLower) != 0 {
                            relativePathLower = try reader.readString()
                        } else {
                            relativePathLower = StringNormalization.precomposedLower(storedPath)
                        }
                    } else {
                        relativePathLower = nil
                    }

                    let pinyinInitials: String = (flags & EntryFlag.hasPinyinInitials) != 0
                        ? try reader.readString()
                        : ""
                    let pinyinFull: String = (flags & EntryFlag.hasPinyinFull) != 0
                        ? try reader.readString()
                        : ""
                    let size: UInt64 = (flags & EntryFlag.hasNonZeroSize) != 0
                        ? try reader.readVarInt()
                        : 0
                    let modifiedAt: TimeInterval = (flags & EntryFlag.hasNonZeroModifiedAt) != 0
                        ? Double(bitPattern: try reader.readUInt64LE())
                        : 0

                    builder.appendEntry(
                        FileEntry(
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
                            relativePathLower: relativePathLower
                        )
                    )
                }

                bucketsByFolder[folderPath] = CompactFolderIndex(base: builder.build())
            }

            guard reader.isAtEnd else {
                throw BinaryError.trailingData
            }

            return CompactIndexSnapshot(
                schemaVersion: schemaVersion,
                folders: folders,
                exclusions: exclusions,
                bucketsByFolder: bucketsByFolder,
                savedAt: savedAt
            )
        }
    }

    @inline(__always)
    private static func prefixForFolder(_ folderPath: String) -> String {
        guard !folderPath.isEmpty else { return "" }
        if folderPath == "/" { return "/" }
        return folderPath.hasSuffix("/") ? folderPath : (folderPath + "/")
    }

    private static func resolveBucketBasePrefix(
        folderPath: String,
        defaultPrefix: String,
        entries: [FileEntry]
    ) -> String {
        guard let firstPath = entries.first?.path else {
            return defaultPrefix
        }
        if !defaultPrefix.isEmpty && firstPath.hasPrefix(defaultPrefix) {
            return defaultPrefix
        }
        let canonical = ExclusionMatcher.canonicalPath(folderPath)
        let canonicalPrefix = prefixForFolder(canonical)
        if !canonicalPrefix.isEmpty && firstPath.hasPrefix(canonicalPrefix) {
            return canonicalPrefix
        }
        return defaultPrefix
    }

    @inline(__always)
    private static func lastPathSegment(of path: String) -> String {
        if let slashIndex = path.lastIndex(of: "/") {
            let afterSlash = path.index(after: slashIndex)
            if afterSlash < path.endIndex {
                return String(path[afterSlash...])
            }
            return ""
        }
        return path
    }

    @inline(__always)
    private static func readUInt32LE(in data: Data, offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }

    // MARK: - Low-Level Binary Writer / Reader

    private struct BinaryWriter {
        var bytes: [UInt8]

        init(initialCapacity: Int) {
            bytes = []
            bytes.reserveCapacity(initialCapacity)
        }

        @inline(__always)
        mutating func writeUInt16LE(_ value: UInt16) {
            bytes.append(UInt8(truncatingIfNeeded: value))
            bytes.append(UInt8(truncatingIfNeeded: value >> 8))
        }

        @inline(__always)
        mutating func writeUInt64LE(_ value: UInt64) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { bytes.append(contentsOf: $0) }
        }

        @inline(__always)
        mutating func writeUUID(_ uuid: UUID) {
            var raw = uuid.uuid
            withUnsafeBytes(of: &raw) { bytes.append(contentsOf: $0) }
        }

        @inline(__always)
        mutating func writeVarInt(_ value: UInt64) {
            var v = value
            while v >= 0x80 {
                bytes.append(UInt8(truncatingIfNeeded: v) | 0x80)
                v >>= 7
            }
            bytes.append(UInt8(truncatingIfNeeded: v))
        }

        @inline(__always)
        mutating func writeString(_ string: String) {
            let utf8 = string.utf8
            writeVarInt(UInt64(utf8.count))
            bytes.append(contentsOf: utf8)
        }

        @inline(__always)
        mutating func writeBytes(_ slice: UnsafeBufferPointer<UInt8>) {
            writeVarInt(UInt64(slice.count))
            if slice.count > 0 {
                bytes.append(contentsOf: slice)
            }
        }

        @inline(__always)
        mutating func writeJoinedPathBytes(
            dirRaw: UnsafeBufferPointer<UInt8>,
            name: UnsafeBufferPointer<UInt8>
        ) {
            writeVarInt(UInt64(dirRaw.count + 1 + name.count))
            if dirRaw.count > 0 {
                bytes.append(contentsOf: dirRaw)
            }
            bytes.append(0x2F)
            if name.count > 0 {
                bytes.append(contentsOf: name)
            }
        }

        mutating func writeStringArray(_ array: [String]) {
            writeVarInt(UInt64(array.count))
            for item in array {
                writeString(item)
            }
        }
    }

    private struct BinaryReader {
        let buffer: UnsafeBufferPointer<UInt8>
        var offset: Int = 0

        var remaining: Int {
            buffer.count - offset
        }

        var isAtEnd: Bool {
            offset == buffer.count
        }

        @inline(__always)
        mutating func readUInt16LE() throws -> UInt16 {
            guard remaining >= 2 else { throw BinaryError.truncatedData }
            let lo = UInt16(buffer[offset])
            let hi = UInt16(buffer[offset + 1]) << 8
            offset += 2
            return lo | hi
        }

        @inline(__always)
        mutating func readUInt64LE() throws -> UInt64 {
            guard remaining >= 8 else { throw BinaryError.truncatedData }
            var value: UInt64 = 0
            for i in 0..<8 {
                value |= UInt64(buffer[offset + i]) << (i * 8)
            }
            offset += 8
            return value
        }

        @inline(__always)
        mutating func readUUID() throws -> UUID {
            guard remaining >= 16 else { throw BinaryError.truncatedData }
            let uuidBytes: uuid_t = (
                buffer[offset], buffer[offset + 1], buffer[offset + 2], buffer[offset + 3],
                buffer[offset + 4], buffer[offset + 5], buffer[offset + 6], buffer[offset + 7],
                buffer[offset + 8], buffer[offset + 9], buffer[offset + 10], buffer[offset + 11],
                buffer[offset + 12], buffer[offset + 13], buffer[offset + 14], buffer[offset + 15]
            )
            offset += 16
            return UUID(uuid: uuidBytes)
        }

        @inline(__always)
        mutating func readVarInt() throws -> UInt64 {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while true {
                guard offset < buffer.count else { throw BinaryError.truncatedData }
                let byte = buffer[offset]
                offset += 1
                if shift >= 64 || (shift == 63 && byte > 1) {
                    throw BinaryError.invalidVarInt
                }
                result |= UInt64(byte & 0x7F) << shift
                if (byte & 0x80) == 0 {
                    return result
                }
                shift += 7
            }
        }

        @inline(__always)
        mutating func readCount() throws -> Int {
            let raw = try readVarInt()
            guard raw <= UInt64(remaining), let count = Int(exactly: raw) else {
                throw BinaryError.truncatedData
            }
            return count
        }

        @inline(__always)
        mutating func readString() throws -> String {
            let byteCount = try readCount()
            guard byteCount > 0 else { return "" }
            let slice = UnsafeBufferPointer(
                start: buffer.baseAddress?.advanced(by: offset),
                count: byteCount
            )
            offset += byteCount
            guard let decoded = String(bytes: slice, encoding: .utf8) else {
                throw BinaryError.invalidUTF8
            }
            return decoded
        }

        @inline(__always)
        mutating func readValidatedUTF8Slice() throws -> UnsafeBufferPointer<UInt8> {
            let byteCount = try readCount()
            guard byteCount > 0 else {
                return UnsafeBufferPointer(start: nil, count: 0)
            }
            let slice = UnsafeBufferPointer(
                start: buffer.baseAddress?.advanced(by: offset),
                count: byteCount
            )
            offset += byteCount
            guard Self.isValidUTF8(slice) else {
                throw BinaryError.invalidUTF8
            }
            return slice
        }

        private static func isValidUTF8(_ slice: UnsafeBufferPointer<UInt8>) -> Bool {
            let count = slice.count
            var i = 0
            while i < count {
                let b0 = slice[i]
                if b0 < 0x80 {
                    i += 1
                    continue
                }
                if b0 >= 0xC2 && b0 <= 0xDF {
                    guard i + 1 < count, (slice[i + 1] & 0xC0) == 0x80 else { return false }
                    i += 2
                } else if b0 == 0xE0 {
                    guard i + 2 < count,
                          slice[i + 1] >= 0xA0 && slice[i + 1] <= 0xBF,
                          (slice[i + 2] & 0xC0) == 0x80 else { return false }
                    i += 3
                } else if (b0 >= 0xE1 && b0 <= 0xEC) || (b0 >= 0xEE && b0 <= 0xEF) {
                    guard i + 2 < count,
                          (slice[i + 1] & 0xC0) == 0x80,
                          (slice[i + 2] & 0xC0) == 0x80 else { return false }
                    i += 3
                } else if b0 == 0xED {
                    guard i + 2 < count,
                          slice[i + 1] >= 0x80 && slice[i + 1] <= 0x9F,
                          (slice[i + 2] & 0xC0) == 0x80 else { return false }
                    i += 3
                } else if b0 == 0xF0 {
                    guard i + 3 < count,
                          slice[i + 1] >= 0x90 && slice[i + 1] <= 0xBF,
                          (slice[i + 2] & 0xC0) == 0x80,
                          (slice[i + 3] & 0xC0) == 0x80 else { return false }
                    i += 4
                } else if b0 >= 0xF1 && b0 <= 0xF3 {
                    guard i + 3 < count,
                          (slice[i + 1] & 0xC0) == 0x80,
                          (slice[i + 2] & 0xC0) == 0x80,
                          (slice[i + 3] & 0xC0) == 0x80 else { return false }
                    i += 4
                } else if b0 == 0xF4 {
                    guard i + 3 < count,
                          slice[i + 1] >= 0x80 && slice[i + 1] <= 0x8F,
                          (slice[i + 2] & 0xC0) == 0x80,
                          (slice[i + 3] & 0xC0) == 0x80 else { return false }
                    i += 4
                } else {
                    return false
                }
            }
            return true
        }

        mutating func readStringArray() throws -> [String] {
            let count = try readCount()
            var result: [String] = []
            result.reserveCapacity(count)
            for _ in 0..<count {
                result.append(try readString())
            }
            return result
        }
    }
}
