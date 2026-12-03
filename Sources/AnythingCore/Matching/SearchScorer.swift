import Darwin
import Dispatch
import Foundation

public struct SearchScorer: Sendable {
    struct ParsedQueryComponents: Sendable {
        let rawTerms: [String]
        let allowedExtensions: Set<String>
    }

    private struct ParsedTerm: Sendable {
        let bytes: [UInt8]
        let isASCII: Bool
        let containsSlash: Bool
        let scalars: [UInt32]
    }

    private struct ParsedQuery: Sendable {
        let terms: [ParsedTerm]
        let allowedExtensions: Set<String>
        let allowedExtensionsUTF8: UTF8ExtensionSet
    }

    private struct ScoredHit: Sendable {
        let bucketIndex: Int
        let entryIndex: Int
        let score: Double
        let kind: MatchKind
        let nameByteCount: Int
    }

    private final class ChunkBucket: @unchecked Sendable {
        var hits: [ScoredHit] = []
    }

    /// `entryIndex >= 0` refers to `compactBuckets[bucketIndex].base.records[entryIndex]`.
    /// `entryIndex < 0` refers to `overlaySnapshots[bucketIndex][-entryIndex - 1]`.
    private struct CompactScoredHit: Sendable {
        let bucketIndex: Int
        let entryIndex: Int
        let score: Double
        let kind: MatchKind
        let nameByteCount: Int
        let isDirectory: Bool
        let size: UInt64
        let modifiedAt: Double
    }

    private final class CompactChunkBucket: @unchecked Sendable {
        var hits: [CompactScoredHit] = []
    }

    public init() {}

    public func score(entries: [FileEntry], query: SearchQuery) -> [SearchResult] {
        score(entries: entries, query: query, frecencyBonuses: [:], parallelThreshold: 1_024)
    }

    public func score(
        entries: [FileEntry],
        query: SearchQuery,
        frecencyBonuses: [String: Double]
    ) -> [SearchResult] {
        score(entries: entries, query: query, frecencyBonuses: frecencyBonuses, parallelThreshold: 1_024)
    }

    public func score(
        buckets: [[FileEntry]],
        query: SearchQuery,
        frecencyBonuses: [String: Double] = [:]
    ) -> [SearchResult] {
        score(buckets: buckets, query: query, frecencyBonuses: frecencyBonuses, parallelThreshold: 1_024)
    }

    func score(
        entries: [FileEntry],
        query: SearchQuery,
        frecencyBonuses: [String: Double] = [:],
        parallelThreshold: Int
    ) -> [SearchResult] {
        guard !entries.isEmpty else { return [] }
        return score(
            buckets: [entries],
            query: query,
            frecencyBonuses: frecencyBonuses,
            parallelThreshold: parallelThreshold
        )
    }

    func score(
        buckets: [[FileEntry]],
        query: SearchQuery,
        frecencyBonuses: [String: Double] = [:],
        parallelThreshold: Int
    ) -> [SearchResult] {
        guard query.maxResults > 0 else { return [] }

        let parsed = Self.parseQuery(query)
        guard !parsed.terms.isEmpty || !parsed.allowedExtensions.isEmpty else {
            return []
        }

        let totalCount = buckets.reduce(0) { $0 + $1.count }
        guard totalCount > 0 else { return [] }

        var hits: [ScoredHit]
        let kindFilter = query.kindFilter
        let sortMode = query.sortMode
        let foldersOnTop = query.foldersOnTop
        let includeHidden = query.includeHidden
        let maxResults = query.maxResults

        if totalCount >= parallelThreshold {
            let processorCount = ProcessInfo.processInfo.activeProcessorCount
            let chunkCount = min(max(2, processorCount), min(8, totalCount))
            let chunkBuckets = (0..<chunkCount).map { _ in ChunkBucket() }
            let baseSize = totalCount / chunkCount
            let remainder = totalCount % chunkCount

            DispatchQueue.concurrentPerform(iterations: chunkCount) { chunkIndex in
                let start = chunkIndex * baseSize + min(chunkIndex, remainder)
                let end = start + baseSize + (chunkIndex < remainder ? 1 : 0)
                var chunkHits: [ScoredHit] = []
                chunkHits.reserveCapacity(min(end - start, maxResults))

                var offset = 0
                for bucketIndex in 0..<buckets.count {
                    let bucket = buckets[bucketIndex]
                    let bucketCount = bucket.count
                    let bucketEnd = offset + bucketCount
                    if bucketEnd > start && offset < end {
                        let localStart = max(start, offset) - offset
                        let localEnd = min(end, bucketEnd) - offset
                        Self.scoreRange(
                            entries: bucket,
                            bucketIndex: bucketIndex,
                            range: localStart..<localEnd,
                            parsed: parsed,
                            includeHidden: includeHidden,
                            kindFilter: kindFilter,
                            frecencyBonuses: frecencyBonuses,
                            into: &chunkHits
                        )
                    }
                    offset = bucketEnd
                    if offset >= end {
                        break
                    }
                }

                if chunkHits.count > maxResults {
                    chunkHits.sort {
                        Self.compareHits(
                            $0,
                            $1,
                            buckets: buckets,
                            sortMode: sortMode,
                            foldersOnTop: foldersOnTop
                        )
                    }
                    chunkHits.removeSubrange(maxResults...)
                }
                chunkBuckets[chunkIndex].hits = chunkHits
            }

            let totalHits = chunkBuckets.reduce(into: 0) { $0 += $1.hits.count }
            hits = []
            hits.reserveCapacity(totalHits)
            for chunkBucket in chunkBuckets {
                hits.append(contentsOf: chunkBucket.hits)
            }
        } else {
            hits = []
            hits.reserveCapacity(min(totalCount, maxResults))
            for bucketIndex in 0..<buckets.count {
                let bucket = buckets[bucketIndex]
                guard !bucket.isEmpty else { continue }
                Self.scoreRange(
                    entries: bucket,
                    bucketIndex: bucketIndex,
                    range: 0..<bucket.count,
                    parsed: parsed,
                    includeHidden: includeHidden,
                    kindFilter: kindFilter,
                    frecencyBonuses: frecencyBonuses,
                    into: &hits
                )
            }
        }

        hits.sort {
            Self.compareHits(
                $0,
                $1,
                buckets: buckets,
                sortMode: sortMode,
                foldersOnTop: foldersOnTop
            )
        }

        let limit = min(hits.count, maxResults)
        var results: [SearchResult] = []
        results.reserveCapacity(limit)
        for hit in hits.prefix(limit) {
            results.append(
                SearchResult(
                    entry: buckets[hit.bucketIndex][hit.entryIndex],
                    score: hit.score,
                    matchedSnippet: nil,
                    matchKind: hit.kind
                )
            )
        }
        return results
    }

    func score(
        compactBuckets: [CompactFolderIndex],
        query: SearchQuery,
        frecencyBonuses: [String: Double] = [:],
        parallelThreshold: Int = 1_024
    ) -> [SearchResult] {
        guard query.maxResults > 0 else { return [] }

        let parsed = Self.parseQuery(query)
        guard !parsed.terms.isEmpty || !parsed.allowedExtensions.isEmpty else {
            return []
        }

        let totalLiveCount = compactBuckets.reduce(0) { $0 + $1.liveCount }
        guard totalLiveCount > 0 else { return [] }

        let kindFilter = query.kindFilter
        let sortMode = query.sortMode
        let foldersOnTop = query.foldersOnTop
        let includeHidden = query.includeHidden
        let maxResults = query.maxResults

        let overlaySnapshots: [[FileEntry]] = compactBuckets.map { bucket in
            bucket.upsertedByPath.isEmpty ? [] : Array(bucket.upsertedByPath.values)
        }

        // Precompute parent directory substring match indices per bucket per term
        let dirMatchTables: [[[Int32]]]
        if parsed.terms.isEmpty {
            dirMatchTables = []
        } else {
            dirMatchTables = compactBuckets.map { bucket in
                let base = bucket.base
                let dirCount = base.dirSpans.count
                return base.withArenaBuffers { bufs in
                    parsed.terms.map { term in
                        var table = [Int32](repeating: -1, count: dirCount)
                        guard dirCount > 1 else { return table }
                        term.bytes.withUnsafeBufferPointer { needle in
                            guard needle.count > 0 else { return }
                            for dirID in 1..<dirCount {
                                let dirBuf = bufs.dirLowerSlice(id: UInt32(dirID))
                                if let idx = Self.utf8IndexOf(dirBuf, needle) {
                                    table[dirID] = Int32(idx)
                                }
                            }
                        }
                        return table
                    }
                }
            }
        }

        let totalBaseRecords = compactBuckets.reduce(0) { $0 + $1.base.records.count }
        var hits: [CompactScoredHit]

        if totalBaseRecords >= parallelThreshold {
            let processorCount = ProcessInfo.processInfo.activeProcessorCount
            let chunkCount = min(max(2, processorCount), min(8, totalBaseRecords))
            let chunkBuckets = (0..<chunkCount).map { _ in CompactChunkBucket() }
            let baseSize = totalBaseRecords / chunkCount
            let remainder = totalBaseRecords % chunkCount

            DispatchQueue.concurrentPerform(iterations: chunkCount) { chunkIndex in
                let start = chunkIndex * baseSize + min(chunkIndex, remainder)
                let end = start + baseSize + (chunkIndex < remainder ? 1 : 0)
                var chunkHits: [CompactScoredHit] = []
                chunkHits.reserveCapacity(min(end - start, maxResults))
                var crossSlashScratch: [UInt8] = []

                let pruneThreshold = max(maxResults * 8, 2_048)
                let subChunkSize = 4_096
                var offset = 0
                for bucketIndex in 0..<compactBuckets.count {
                    let bucket = compactBuckets[bucketIndex]
                    let bucketCount = bucket.base.records.count
                    let bucketEnd = offset + bucketCount
                    if bucketEnd > start && offset < end {
                        let localStart = max(start, offset) - offset
                        let localEnd = min(end, bucketEnd) - offset
                        var cursor = localStart
                        while cursor < localEnd {
                            let stepEnd = min(cursor + subChunkSize, localEnd)
                            Self.scoreCompactBaseRange(
                                bucket: bucket,
                                bucketIndex: bucketIndex,
                                range: cursor..<stepEnd,
                                parsed: parsed,
                                dirMatchTablesForBucket: parsed.terms.isEmpty ? [] : dirMatchTables[bucketIndex],
                                includeHidden: includeHidden,
                                kindFilter: kindFilter,
                                frecencyBonuses: frecencyBonuses,
                                crossSlashScratch: &crossSlashScratch,
                                into: &chunkHits
                            )
                            if chunkHits.count >= pruneThreshold {
                                chunkHits.sort {
                                    Self.compareCompactHits(
                                        $0,
                                        $1,
                                        compactBuckets: compactBuckets,
                                        overlaySnapshots: overlaySnapshots,
                                        sortMode: sortMode,
                                        foldersOnTop: foldersOnTop
                                    )
                                }
                                chunkHits.removeSubrange(maxResults...)
                            }
                            cursor = stepEnd
                        }
                    }
                    offset = bucketEnd
                    if offset >= end {
                        break
                    }
                }

                if chunkHits.count > maxResults {
                    chunkHits.sort {
                        Self.compareCompactHits(
                            $0,
                            $1,
                            compactBuckets: compactBuckets,
                            overlaySnapshots: overlaySnapshots,
                            sortMode: sortMode,
                            foldersOnTop: foldersOnTop
                        )
                    }
                    chunkHits.removeSubrange(maxResults...)
                }
                chunkBuckets[chunkIndex].hits = chunkHits
            }

            let totalHits = chunkBuckets.reduce(into: 0) { $0 += $1.hits.count }
            hits = []
            hits.reserveCapacity(totalHits)
            for chunkBucket in chunkBuckets {
                hits.append(contentsOf: chunkBucket.hits)
            }
        } else {
            hits = []
            hits.reserveCapacity(min(totalLiveCount, maxResults))
            var crossSlashScratch: [UInt8] = []
            for bucketIndex in 0..<compactBuckets.count {
                let bucket = compactBuckets[bucketIndex]
                guard !bucket.base.records.isEmpty else { continue }
                Self.scoreCompactBaseRange(
                    bucket: bucket,
                    bucketIndex: bucketIndex,
                    range: 0..<bucket.base.records.count,
                    parsed: parsed,
                    dirMatchTablesForBucket: parsed.terms.isEmpty ? [] : dirMatchTables[bucketIndex],
                    includeHidden: includeHidden,
                    kindFilter: kindFilter,
                    frecencyBonuses: frecencyBonuses,
                    crossSlashScratch: &crossSlashScratch,
                    into: &hits
                )
            }
        }

        // Score lightweight incremental overlays (if any)
        for bucketIndex in 0..<overlaySnapshots.count {
            let overlayEntries = overlaySnapshots[bucketIndex]
            guard !overlayEntries.isEmpty else { continue }
            Self.scoreCompactOverlay(
                entries: overlayEntries,
                bucketIndex: bucketIndex,
                parsed: parsed,
                includeHidden: includeHidden,
                kindFilter: kindFilter,
                frecencyBonuses: frecencyBonuses,
                into: &hits
            )
        }

        hits.sort {
            Self.compareCompactHits(
                $0,
                $1,
                compactBuckets: compactBuckets,
                overlaySnapshots: overlaySnapshots,
                sortMode: sortMode,
                foldersOnTop: foldersOnTop
            )
        }

        let limit = min(hits.count, maxResults)
        var results: [SearchResult] = []
        results.reserveCapacity(limit)
        for hit in hits.prefix(limit) {
            let entry: FileEntry
            if hit.entryIndex >= 0 {
                entry = compactBuckets[hit.bucketIndex].base.materializeEntry(at: hit.entryIndex)
            } else {
                entry = overlaySnapshots[hit.bucketIndex][-hit.entryIndex - 1]
            }
            results.append(
                SearchResult(
                    entry: entry,
                    score: hit.score,
                    matchedSnippet: nil,
                    matchKind: hit.kind
                )
            )
        }
        return results
    }

    public static func compareResults(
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
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
        case .modifiedDate:
            if lhsEntry.modifiedAt != rhsEntry.modifiedAt {
                return lhsEntry.modifiedAt > rhsEntry.modifiedAt
            }
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
        case .fileSize:
            if !foldersOnTop && lhsEntry.isDirectory != rhsEntry.isDirectory {
                return !lhsEntry.isDirectory
            }
            if lhsEntry.size != rhsEntry.size {
                return lhsEntry.size > rhsEntry.size
            }
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
        }

        let lhsLen = lhsEntry.nameLower.utf8.count
        let rhsLen = rhsEntry.nameLower.utf8.count
        if lhsLen != rhsLen {
            return lhsLen < rhsLen
        }
        if lhsEntry.nameLower != rhsEntry.nameLower {
            return lhsEntry.nameLower < rhsEntry.nameLower
        }
        return lhsEntry.path < rhsEntry.path
    }

    private static func scoreRange(
        entries: [FileEntry],
        bucketIndex: Int,
        range: Range<Int>,
        parsed: ParsedQuery,
        includeHidden: Bool,
        kindFilter: EntryKindFilter,
        frecencyBonuses: [String: Double],
        into hits: inout [ScoredHit]
    ) {
        guard !range.isEmpty else { return }
        let hasExtFilter = !parsed.allowedExtensions.isEmpty
        let hasFrecency = !frecencyBonuses.isEmpty

        if parsed.terms.isEmpty {
            for entryIndex in range {
                let entry = entries[entryIndex]
                if !includeHidden && entry.isHidden {
                    continue
                }
                if !kindFilter.matches(isDirectory: entry.isDirectory) {
                    continue
                }
                if hasExtFilter && !parsed.allowedExtensions.contains(entry.extLower) {
                    continue
                }
                let nameByteCount = withUTF8Buffer(entry.nameLower) { $0.count }
                var finalScore = 100.0
                if hasFrecency, let bonus = frecencyBonuses[entry.path] {
                    finalScore += bonus
                }
                hits.append(
                    ScoredHit(
                        bucketIndex: bucketIndex,
                        entryIndex: entryIndex,
                        score: finalScore,
                        kind: .extensionOnly,
                        nameByteCount: nameByteCount
                    )
                )
            }
            return
        }

        if parsed.terms.count == 1 {
            let term = parsed.terms[0]
            term.bytes.withUnsafeBufferPointer { needle in
                guard needle.count > 0 else { return }

                for entryIndex in range {
                    let entry = entries[entryIndex]
                    if !includeHidden && entry.isHidden {
                        continue
                    }
                    if !kindFilter.matches(isDirectory: entry.isDirectory) {
                        continue
                    }
                    if hasExtFilter && !parsed.allowedExtensions.contains(entry.extLower) {
                        continue
                    }
                    if let match = scoreTerm(
                        needle: needle,
                        isASCII: term.isASCII,
                        needleScalars: term.scalars,
                        on: entry
                    ) {
                        var finalScore = match.score
                        if hasFrecency, let bonus = frecencyBonuses[entry.path] {
                            finalScore += bonus
                        }
                        hits.append(
                            ScoredHit(
                                bucketIndex: bucketIndex,
                                entryIndex: entryIndex,
                                score: finalScore,
                                kind: match.kind,
                                nameByteCount: match.nameByteCount
                            )
                        )
                    }
                }
            }
            return
        }

        var accumulated: [(UnsafeBufferPointer<UInt8>, Bool, [UInt32])] = []
        accumulated.reserveCapacity(parsed.terms.count)
        withTermBuffers(parsed.terms[...], accumulated: &accumulated) { termBuffers in
            for entryIndex in range {
                let entry = entries[entryIndex]
                if !includeHidden && entry.isHidden {
                    continue
                }
                if !kindFilter.matches(isDirectory: entry.isDirectory) {
                    continue
                }
                if hasExtFilter && !parsed.allowedExtensions.contains(entry.extLower) {
                    continue
                }

                var totalScore = 0.0
                var bestTermScore = -Double.infinity
                var bestKind: MatchKind = .pathMatch
                var nameByteCount = 0
                var matchedAll = true

                for (needle, isASCII, needleScalars) in termBuffers {
                    guard let match = scoreTerm(
                        needle: needle,
                        isASCII: isASCII,
                        needleScalars: needleScalars,
                        on: entry
                    ) else {
                        matchedAll = false
                        break
                    }
                    totalScore += match.score
                    nameByteCount = match.nameByteCount
                    if match.score > bestTermScore {
                        bestTermScore = match.score
                        bestKind = match.kind
                    }
                }

                if matchedAll {
                    if hasFrecency, let bonus = frecencyBonuses[entry.path] {
                        totalScore += bonus
                    }
                    hits.append(
                        ScoredHit(
                            bucketIndex: bucketIndex,
                            entryIndex: entryIndex,
                            score: totalScore,
                            kind: bestKind,
                            nameByteCount: nameByteCount
                        )
                    )
                }
            }
        }
    }

    private static func withTermBuffers<T>(
        _ terms: ArraySlice<ParsedTerm>,
        accumulated: inout [(UnsafeBufferPointer<UInt8>, Bool, [UInt32])],
        _ body: ([(UnsafeBufferPointer<UInt8>, Bool, [UInt32])]) -> T
    ) -> T {
        guard let first = terms.first else {
            return body(accumulated)
        }
        return first.bytes.withUnsafeBufferPointer { buf in
            accumulated.append((buf, first.isASCII, first.scalars))
            defer { accumulated.removeLast() }
            return withTermBuffers(terms.dropFirst(), accumulated: &accumulated, body)
        }
    }

    @inline(__always)
    private static func compareHits(
        _ lhs: ScoredHit,
        _ rhs: ScoredHit,
        buckets: [[FileEntry]],
        sortMode: SearchSortMode,
        foldersOnTop: Bool
    ) -> Bool {
        let lhsEntry = buckets[lhs.bucketIndex][lhs.entryIndex]
        let rhsEntry = buckets[rhs.bucketIndex][rhs.entryIndex]

        if foldersOnTop && lhsEntry.isDirectory != rhsEntry.isDirectory {
            return lhsEntry.isDirectory
        }

        switch sortMode {
        case .relevance:
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
        case .modifiedDate:
            if lhsEntry.modifiedAt != rhsEntry.modifiedAt {
                return lhsEntry.modifiedAt > rhsEntry.modifiedAt
            }
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
        case .fileSize:
            if !foldersOnTop && lhsEntry.isDirectory != rhsEntry.isDirectory {
                return !lhsEntry.isDirectory
            }
            if lhsEntry.size != rhsEntry.size {
                return lhsEntry.size > rhsEntry.size
            }
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
        }

        if lhs.nameByteCount != rhs.nameByteCount {
            return lhs.nameByteCount < rhs.nameByteCount
        }
        if lhsEntry.nameLower != rhsEntry.nameLower {
            return lhsEntry.nameLower < rhsEntry.nameLower
        }
        if lhsEntry.path != rhsEntry.path {
            return lhsEntry.path < rhsEntry.path
        }
        if lhs.bucketIndex != rhs.bucketIndex {
            return lhs.bucketIndex < rhs.bucketIndex
        }
        return lhs.entryIndex < rhs.entryIndex
    }

    // MARK: - Compact Arena Scoring

    private static func scoreCompactBaseRange(
        bucket: CompactFolderIndex,
        bucketIndex: Int,
        range: Range<Int>,
        parsed: ParsedQuery,
        dirMatchTablesForBucket: [[Int32]],
        includeHidden: Bool,
        kindFilter: EntryKindFilter,
        frecencyBonuses: [String: Double],
        crossSlashScratch: inout [UInt8],
        into hits: inout [CompactScoredHit]
    ) {
        guard !range.isEmpty else { return }
        let base = bucket.base
        let deleted = bucket.deletedBaseIndices
        let hasDeletions = !deleted.isEmpty
        let hasExtFilter = !parsed.allowedExtensionsUTF8.isEmpty
        let extMatcher = parsed.allowedExtensionsUTF8
        let hasFrecency = !frecencyBonuses.isEmpty

        base.withArenaBuffers { bufs in
            let records = bufs.records

            if parsed.terms.isEmpty {
                for idx in range {
                    if hasDeletions && deleted.contains(idx) { continue }
                    let rec = records[idx]
                    if !includeHidden && rec.isHidden { continue }
                    if !kindFilter.matches(isDirectory: rec.isDirectory) { continue }

                    if rec.hasCustomOverride, let custom = base.customOverrides[idx] {
                        if hasExtFilter && !parsed.allowedExtensions.contains(custom.extLower) { continue }
                        let nameByteCount = withUTF8Buffer(custom.nameLower) { $0.count }
                        var finalScore = 100.0
                        if hasFrecency, let bonus = frecencyBonuses[custom.path] {
                            finalScore += bonus
                        }
                        hits.append(
                            CompactScoredHit(
                                bucketIndex: bucketIndex,
                                entryIndex: idx,
                                score: finalScore,
                                kind: .extensionOnly,
                                nameByteCount: nameByteCount,
                                isDirectory: custom.isDirectory,
                                size: custom.size,
                                modifiedAt: custom.modifiedAt
                            )
                        )
                        continue
                    }

                    if hasExtFilter && !extMatcher.contains(bufs.extLowerSlice(record: rec)) {
                        continue
                    }
                    var finalScore = 100.0
                    if hasFrecency, let bonus = frecencyBonuses[base.materializePath(at: idx)] {
                        finalScore += bonus
                    }
                    hits.append(
                        CompactScoredHit(
                            bucketIndex: bucketIndex,
                            entryIndex: idx,
                            score: finalScore,
                            kind: .extensionOnly,
                            nameByteCount: Int(rec.nameLowerLen),
                            isDirectory: rec.isDirectory,
                            size: rec.size,
                            modifiedAt: rec.modifiedAt
                        )
                    )
                }
                return
            }

            if parsed.terms.count == 1 {
                let term = parsed.terms[0]
                let dirMatchIdx = dirMatchTablesForBucket[0]
                term.bytes.withUnsafeBufferPointer { needle in
                    guard needle.count > 0 else { return }
                    for idx in range {
                        if hasDeletions && deleted.contains(idx) { continue }
                        let rec = records[idx]
                        if !includeHidden && rec.isHidden { continue }
                        if !kindFilter.matches(isDirectory: rec.isDirectory) { continue }

                        if rec.hasCustomOverride, let custom = base.customOverrides[idx] {
                            if hasExtFilter && !parsed.allowedExtensions.contains(custom.extLower) { continue }
                            if let match = scoreTerm(
                                needle: needle,
                                isASCII: term.isASCII,
                                needleScalars: term.scalars,
                                on: custom
                            ) {
                                var finalScore = match.score
                                if hasFrecency, let bonus = frecencyBonuses[custom.path] {
                                    finalScore += bonus
                                }
                                hits.append(
                                    CompactScoredHit(
                                        bucketIndex: bucketIndex,
                                        entryIndex: idx,
                                        score: finalScore,
                                        kind: match.kind,
                                        nameByteCount: match.nameByteCount,
                                        isDirectory: custom.isDirectory,
                                        size: custom.size,
                                        modifiedAt: custom.modifiedAt
                                    )
                                )
                            }
                            continue
                        }

                        if hasExtFilter && !extMatcher.contains(bufs.extLowerSlice(record: rec)) {
                            continue
                        }

                        if let match = scoreCompactRecord(
                            base: base,
                            bufs: bufs,
                            recordIndex: idx,
                            record: rec,
                            needle: needle,
                            isASCII: term.isASCII,
                            containsSlash: term.containsSlash,
                            needleScalars: term.scalars,
                            dirMatchIdx: dirMatchIdx,
                            crossSlashScratch: &crossSlashScratch
                        ) {
                            var finalScore = match.score
                            if hasFrecency, let bonus = frecencyBonuses[base.materializePath(at: idx)] {
                                finalScore += bonus
                            }
                            hits.append(
                                CompactScoredHit(
                                    bucketIndex: bucketIndex,
                                    entryIndex: idx,
                                    score: finalScore,
                                    kind: match.kind,
                                    nameByteCount: match.nameByteCount,
                                    isDirectory: rec.isDirectory,
                                    size: rec.size,
                                    modifiedAt: rec.modifiedAt
                                )
                            )
                        }
                    }
                }
                return
            }

            // Multi-term path
            var accumulated: [(UnsafeBufferPointer<UInt8>, Bool, Bool, [UInt32])] = []
            accumulated.reserveCapacity(parsed.terms.count)
            withCompactTermBuffers(parsed.terms[...], accumulated: &accumulated) { termBuffers in
                for idx in range {
                    if hasDeletions && deleted.contains(idx) { continue }
                    let rec = records[idx]
                    if !includeHidden && rec.isHidden { continue }
                    if !kindFilter.matches(isDirectory: rec.isDirectory) { continue }

                    if rec.hasCustomOverride, let custom = base.customOverrides[idx] {
                        if hasExtFilter && !parsed.allowedExtensions.contains(custom.extLower) { continue }
                        var totalScore = 0.0
                        var bestTermScore = -Double.infinity
                        var bestKind: MatchKind = .pathMatch
                        var nameByteCount = 0
                        var matchedAll = true

                        for (needle, isASCII, _, needleScalars) in termBuffers {
                            guard let match = scoreTerm(
                                needle: needle,
                                isASCII: isASCII,
                                needleScalars: needleScalars,
                                on: custom
                            ) else {
                                matchedAll = false
                                break
                            }
                            totalScore += match.score
                            nameByteCount = match.nameByteCount
                            if match.score > bestTermScore {
                                bestTermScore = match.score
                                bestKind = match.kind
                            }
                        }

                        if matchedAll {
                            if hasFrecency, let bonus = frecencyBonuses[custom.path] {
                                totalScore += bonus
                            }
                            hits.append(
                                CompactScoredHit(
                                    bucketIndex: bucketIndex,
                                    entryIndex: idx,
                                    score: totalScore,
                                    kind: bestKind,
                                    nameByteCount: nameByteCount,
                                    isDirectory: custom.isDirectory,
                                    size: custom.size,
                                    modifiedAt: custom.modifiedAt
                                )
                            )
                        }
                        continue
                    }

                    if hasExtFilter && !extMatcher.contains(bufs.extLowerSlice(record: rec)) {
                        continue
                    }

                    var totalScore = 0.0
                    var bestTermScore = -Double.infinity
                    var bestKind: MatchKind = .pathMatch
                    var nameByteCount = 0
                    var matchedAll = true

                    for termIdx in 0..<termBuffers.count {
                        let (needle, isASCII, containsSlash, needleScalars) = termBuffers[termIdx]
                        guard let match = scoreCompactRecord(
                            base: base,
                            bufs: bufs,
                            recordIndex: idx,
                            record: rec,
                            needle: needle,
                            isASCII: isASCII,
                            containsSlash: containsSlash,
                            needleScalars: needleScalars,
                            dirMatchIdx: dirMatchTablesForBucket[termIdx],
                            crossSlashScratch: &crossSlashScratch
                        ) else {
                            matchedAll = false
                            break
                        }
                        totalScore += match.score
                        nameByteCount = match.nameByteCount
                        if match.score > bestTermScore {
                            bestTermScore = match.score
                            bestKind = match.kind
                        }
                    }

                    if matchedAll {
                        if hasFrecency, let bonus = frecencyBonuses[base.materializePath(at: idx)] {
                            totalScore += bonus
                        }
                        hits.append(
                            CompactScoredHit(
                                bucketIndex: bucketIndex,
                                entryIndex: idx,
                                score: totalScore,
                                kind: bestKind,
                                nameByteCount: nameByteCount,
                                isDirectory: rec.isDirectory,
                                size: rec.size,
                                modifiedAt: rec.modifiedAt
                            )
                        )
                    }
                }
            }
        }
    }

    private static func scoreCompactOverlay(
        entries: [FileEntry],
        bucketIndex: Int,
        parsed: ParsedQuery,
        includeHidden: Bool,
        kindFilter: EntryKindFilter,
        frecencyBonuses: [String: Double],
        into hits: inout [CompactScoredHit]
    ) {
        var overlayHits: [ScoredHit] = []
        overlayHits.reserveCapacity(min(entries.count, 32))
        scoreRange(
            entries: entries,
            bucketIndex: bucketIndex,
            range: 0..<entries.count,
            parsed: parsed,
            includeHidden: includeHidden,
            kindFilter: kindFilter,
            frecencyBonuses: frecencyBonuses,
            into: &overlayHits
        )
        for hit in overlayHits {
            let entry = entries[hit.entryIndex]
            hits.append(
                CompactScoredHit(
                    bucketIndex: hit.bucketIndex,
                    entryIndex: -(hit.entryIndex + 1),
                    score: hit.score,
                    kind: hit.kind,
                    nameByteCount: hit.nameByteCount,
                    isDirectory: entry.isDirectory,
                    size: entry.size,
                    modifiedAt: entry.modifiedAt
                )
            )
        }
    }

    private static func withCompactTermBuffers<T>(
        _ terms: ArraySlice<ParsedTerm>,
        accumulated: inout [(UnsafeBufferPointer<UInt8>, Bool, Bool, [UInt32])],
        _ body: ([(UnsafeBufferPointer<UInt8>, Bool, Bool, [UInt32])]) -> T
    ) -> T {
        guard let first = terms.first else {
            return body(accumulated)
        }
        return first.bytes.withUnsafeBufferPointer { buf in
            accumulated.append((buf, first.isASCII, first.containsSlash, first.scalars))
            defer { accumulated.removeLast() }
            return withCompactTermBuffers(terms.dropFirst(), accumulated: &accumulated, body)
        }
    }

    private static func scoreCompactRecord(
        base: CompactFolderIndex.Base,
        bufs: CompactFolderIndex.Base.ArenaBuffers,
        recordIndex: Int,
        record: CompactFolderIndex.CompactRecord,
        needle: UnsafeBufferPointer<UInt8>,
        isASCII: Bool,
        containsSlash: Bool,
        needleScalars: [UInt32],
        dirMatchIdx: [Int32],
        crossSlashScratch: inout [UInt8]
    ) -> (score: Double, kind: MatchKind, nameByteCount: Int)? {
        guard needle.count > 0 else { return nil }
        let nameBuffer = bufs.nameLowerSlice(record: record)
        let nameByteCount = nameBuffer.count
        let (initBuffer, fullBuffer) = bufs.pinyinSlices(record: record)

        if let nameOrPinyinMatch = scoreNameAndPinyin(
            needle: needle,
            isASCII: isASCII,
            needleScalars: needleScalars,
            nameBuffer: nameBuffer,
            extByteCount: Int(record.extLen),
            initialsBuffer: initBuffer,
            fullBuffer: fullBuffer
        ) {
            return (nameOrPinyinMatch.score, nameOrPinyinMatch.kind, nameByteCount)
        }

        // Priority 7: Path substring match
        if !record.hasRelativePathLower {
            let pathLower = base.materializeEntry(at: recordIndex).pathLower
            let pathMatch: (score: Double, kind: MatchKind)? = withUTF8Buffer(pathLower) { pathBuffer in
                if let idx = utf8IndexOf(pathBuffer, needle) {
                    let posRatio = Double(idx) / Double(max(1, pathBuffer.count))
                    let lenRatio = Double(needle.count) / Double(max(1, pathBuffer.count))
                    return (220.0 + 40.0 * posRatio + 20.0 * lenRatio, .pathMatch)
                }
                return nil
            }
            if let pathMatch {
                return (pathMatch.score, pathMatch.kind, nameByteCount)
            }
            return nil
        }

        let dirID = Int(record.parentDirID)
        if dirID == 0 {
            // relativePathLower == nameLower, which already failed Priority 3
            return nil
        }

        let dirLowerLen = Int(bufs.dirSpans[dirID].lowerLen)
        let pathLen = dirLowerLen + 1 + nameByteCount
        let preMatchedIdx = dirMatchIdx[dirID]
        if preMatchedIdx >= 0 {
            let idx = Int(preMatchedIdx)
            let posRatio = Double(idx) / Double(max(1, pathLen))
            let lenRatio = Double(needle.count) / Double(max(1, pathLen))
            return (220.0 + 40.0 * posRatio + 20.0 * lenRatio, .pathMatch, nameByteCount)
        }

        if containsSlash {
            let prefixTake = min(dirLowerLen, needle.count - 1)
            let suffixTake = min(nameByteCount, needle.count - 1)
            let windowLen = prefixTake + 1 + suffixTake
            if windowLen >= needle.count {
                crossSlashScratch.removeAll(keepingCapacity: true)
                if crossSlashScratch.capacity < windowLen {
                    crossSlashScratch.reserveCapacity(windowLen)
                }
                if prefixTake > 0 {
                    let dirBuf = bufs.dirLowerSlice(id: record.parentDirID)
                    if let dirBase = dirBuf.baseAddress {
                        let tail = UnsafeBufferPointer(
                            start: dirBase.advanced(by: dirLowerLen - prefixTake),
                            count: prefixTake
                        )
                        crossSlashScratch.append(contentsOf: tail)
                    }
                }
                crossSlashScratch.append(0x2F)
                if suffixTake > 0, let nameBase = nameBuffer.baseAddress {
                    let head = UnsafeBufferPointer(start: nameBase, count: suffixTake)
                    crossSlashScratch.append(contentsOf: head)
                }
                let crossIdx: Int? = crossSlashScratch.withUnsafeBufferPointer { windowBuf in
                    utf8IndexOf(windowBuf, needle)
                }
                if let localIdx = crossIdx {
                    let globalIdx = (dirLowerLen - prefixTake) + localIdx
                    let posRatio = Double(globalIdx) / Double(max(1, pathLen))
                    let lenRatio = Double(needle.count) / Double(max(1, pathLen))
                    return (220.0 + 40.0 * posRatio + 20.0 * lenRatio, .pathMatch, nameByteCount)
                }
            }
        }

        return nil
    }

    @inline(__always)
    private static func compareCompactHits(
        _ lhs: CompactScoredHit,
        _ rhs: CompactScoredHit,
        compactBuckets: [CompactFolderIndex],
        overlaySnapshots: [[FileEntry]],
        sortMode: SearchSortMode,
        foldersOnTop: Bool
    ) -> Bool {
        if foldersOnTop && lhs.isDirectory != rhs.isDirectory {
            return lhs.isDirectory
        }

        switch sortMode {
        case .relevance:
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
        case .modifiedDate:
            if lhs.modifiedAt != rhs.modifiedAt {
                return lhs.modifiedAt > rhs.modifiedAt
            }
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
        case .fileSize:
            if !foldersOnTop && lhs.isDirectory != rhs.isDirectory {
                return !lhs.isDirectory
            }
            if lhs.size != rhs.size {
                return lhs.size > rhs.size
            }
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
        }

        if lhs.nameByteCount != rhs.nameByteCount {
            return lhs.nameByteCount < rhs.nameByteCount
        }

        let nameOrder = compareCompactNameLower(
            lhs,
            rhs,
            compactBuckets: compactBuckets,
            overlaySnapshots: overlaySnapshots
        )
        if nameOrder != 0 {
            return nameOrder < 0
        }

        let pathOrder = compareCompactPath(
            lhs,
            rhs,
            compactBuckets: compactBuckets,
            overlaySnapshots: overlaySnapshots
        )
        if pathOrder != 0 {
            return pathOrder < 0
        }
        if lhs.bucketIndex != rhs.bucketIndex {
            return lhs.bucketIndex < rhs.bucketIndex
        }
        let lhsOrder = lhs.entryIndex >= 0
            ? lhs.entryIndex
            : (compactBuckets[lhs.bucketIndex].base.records.count + (-lhs.entryIndex - 1))
        let rhsOrder = rhs.entryIndex >= 0
            ? rhs.entryIndex
            : (compactBuckets[rhs.bucketIndex].base.records.count + (-rhs.entryIndex - 1))
        return lhsOrder < rhsOrder
    }

    @inline(__always)
    private static func compactHitPath(
        _ hit: CompactScoredHit,
        compactBuckets: [CompactFolderIndex],
        overlaySnapshots: [[FileEntry]]
    ) -> String {
        if hit.entryIndex >= 0 {
            return compactBuckets[hit.bucketIndex].base.materializePath(at: hit.entryIndex)
        } else {
            return overlaySnapshots[hit.bucketIndex][-hit.entryIndex - 1].path
        }
    }

    private static func compareCompactNameLower(
        _ lhs: CompactScoredHit,
        _ rhs: CompactScoredHit,
        compactBuckets: [CompactFolderIndex],
        overlaySnapshots: [[FileEntry]]
    ) -> Int {
        // Fast zero-allocation path when both are standard base records
        if lhs.entryIndex >= 0 && rhs.entryIndex >= 0 {
            let lhsBase = compactBuckets[lhs.bucketIndex].base
            let rhsBase = compactBuckets[rhs.bucketIndex].base
            let lhsRec = lhsBase.records[lhs.entryIndex]
            let rhsRec = rhsBase.records[rhs.entryIndex]
            if !lhsRec.hasCustomOverride && !rhsRec.hasCustomOverride {
                if lhsRec.isNameLowerASCII && rhsRec.isNameLowerASCII {
                    return lhsBase.withNameLowerBytes(record: lhsRec) { lBuf in
                        rhsBase.withNameLowerBytes(record: rhsRec) { rBuf in
                            compareByteBuffers(lBuf, rBuf)
                        }
                    }
                }
                return lhsBase.withNameLowerBytes(record: lhsRec) { lBuf in
                    rhsBase.withNameLowerBytes(record: rhsRec) { rBuf in
                        if utf8Equals(lBuf, rBuf) {
                            return 0
                        }
                        let lStr = String(decoding: lBuf, as: UTF8.self)
                        let rStr = String(decoding: rBuf, as: UTF8.self)
                        if lStr == rStr { return 0 }
                        return lStr < rStr ? -1 : 1
                    }
                }
            }
        }

        let lStr: String = lhs.entryIndex >= 0
            ? compactBuckets[lhs.bucketIndex].base.materializeNameLower(at: lhs.entryIndex)
            : overlaySnapshots[lhs.bucketIndex][-lhs.entryIndex - 1].nameLower
        let rStr: String = rhs.entryIndex >= 0
            ? compactBuckets[rhs.bucketIndex].base.materializeNameLower(at: rhs.entryIndex)
            : overlaySnapshots[rhs.bucketIndex][-rhs.entryIndex - 1].nameLower
        if lStr == rStr { return 0 }
        return lStr < rStr ? -1 : 1
    }

    private static func compareCompactPath(
        _ lhs: CompactScoredHit,
        _ rhs: CompactScoredHit,
        compactBuckets: [CompactFolderIndex],
        overlaySnapshots: [[FileEntry]]
    ) -> Int {
        // Fast zero-allocation segmented ASCII path comparison when both are standard pure-ASCII base records
        if lhs.entryIndex >= 0 && rhs.entryIndex >= 0 {
            let lhsBase = compactBuckets[lhs.bucketIndex].base
            let rhsBase = compactBuckets[rhs.bucketIndex].base
            let lhsRec = lhsBase.records[lhs.entryIndex]
            let rhsRec = rhsBase.records[rhs.entryIndex]
            if !lhsRec.hasCustomOverride && !rhsRec.hasCustomOverride,
               lhsBase.isBasePrefixASCII && rhsBase.isBasePrefixASCII,
               lhsRec.isNameASCII && rhsRec.isNameASCII,
               lhsBase.isDirRawASCII(id: lhsRec.parentDirID) && rhsBase.isDirRawASCII(id: rhsRec.parentDirID) {
                let sameBasePrefix = (lhsBase === rhsBase) || (lhsBase.basePrefixUTF8 == rhsBase.basePrefixUTF8)
                if lhsBase === rhsBase && lhsRec.parentDirID == rhsRec.parentDirID {
                    return lhsBase.withNameBytes(record: lhsRec) { lName in
                        rhsBase.withNameBytes(record: rhsRec) { rName in
                            compareByteBuffers(lName, rName)
                        }
                    }
                }
                return lhsBase.basePrefixUTF8.withUnsafeBufferPointer { lPrefix in
                    rhsBase.basePrefixUTF8.withUnsafeBufferPointer { rPrefix in
                        lhsBase.withDirRawBytes(id: lhsRec.parentDirID) { lDir in
                            rhsBase.withDirRawBytes(id: rhsRec.parentDirID) { rDir in
                                lhsBase.withNameBytes(record: lhsRec) { lName in
                                    rhsBase.withNameBytes(record: rhsRec) { rName in
                                        compareSegmentedASCIIPath(
                                            skipPrefix: sameBasePrefix,
                                            lPrefix: lPrefix, lDir: lDir, lName: lName,
                                            rPrefix: rPrefix, rDir: rDir, rName: rName
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        let lhsPath = compactHitPath(lhs, compactBuckets: compactBuckets, overlaySnapshots: overlaySnapshots)
        let rhsPath = compactHitPath(rhs, compactBuckets: compactBuckets, overlaySnapshots: overlaySnapshots)
        if lhsPath == rhsPath { return 0 }
        return lhsPath < rhsPath ? -1 : 1
    }

    @inline(__always)
    private static func compareByteBuffers(
        _ a: UnsafeBufferPointer<UInt8>,
        _ b: UnsafeBufferPointer<UInt8>
    ) -> Int {
        let minCount = min(a.count, b.count)
        if minCount > 0, let aPtr = a.baseAddress, let bPtr = b.baseAddress {
            let cmp = memcmp(aPtr, bPtr, minCount)
            if cmp != 0 { return cmp < 0 ? -1 : 1 }
        }
        if a.count == b.count { return 0 }
        return a.count < b.count ? -1 : 1
    }

    private struct PathSegmentCursor {
        let s0: UnsafeBufferPointer<UInt8>
        let s1: UnsafeBufferPointer<UInt8>
        let s2: UnsafeBufferPointer<UInt8>
        let s3: UnsafeBufferPointer<UInt8>
        var segIdx: Int = 0
        var offset: Int = 0

        @inline(__always)
        mutating func currentSegment() -> UnsafeBufferPointer<UInt8>? {
            while segIdx < 4 {
                let seg: UnsafeBufferPointer<UInt8>
                switch segIdx {
                case 0: seg = s0
                case 1: seg = s1
                case 2: seg = s2
                default: seg = s3
                }
                if offset < seg.count {
                    return seg
                }
                segIdx += 1
                offset = 0
            }
            return nil
        }
    }

    private static func compareSegmentedASCIIPath(
        skipPrefix: Bool,
        lPrefix: UnsafeBufferPointer<UInt8>,
        lDir: UnsafeBufferPointer<UInt8>,
        lName: UnsafeBufferPointer<UInt8>,
        rPrefix: UnsafeBufferPointer<UInt8>,
        rDir: UnsafeBufferPointer<UInt8>,
        rName: UnsafeBufferPointer<UInt8>
    ) -> Int {
        let empty = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
        var slashByte: UInt8 = 0x2F
        return withUnsafePointer(to: &slashByte) { slashPtr in
            let slashBuf = UnsafeBufferPointer(start: slashPtr, count: 1)
            var lhs = PathSegmentCursor(
                s0: skipPrefix ? empty : lPrefix,
                s1: lDir,
                s2: lDir.isEmpty ? empty : slashBuf,
                s3: lName
            )
            var rhs = PathSegmentCursor(
                s0: skipPrefix ? empty : rPrefix,
                s1: rDir,
                s2: rDir.isEmpty ? empty : slashBuf,
                s3: rName
            )
            while true {
                let lSegOpt = lhs.currentSegment()
                let rSegOpt = rhs.currentSegment()
                guard let lSeg = lSegOpt, let rSeg = rSegOpt else {
                    if lSegOpt == nil && rSegOpt == nil { return 0 }
                    return lSegOpt == nil ? -1 : 1
                }
                let lRem = lSeg.count - lhs.offset
                let rRem = rSeg.count - rhs.offset
                let step = min(lRem, rRem)
                if step > 0, let lBase = lSeg.baseAddress, let rBase = rSeg.baseAddress {
                    let cmp = memcmp(lBase.advanced(by: lhs.offset), rBase.advanced(by: rhs.offset), step)
                    if cmp != 0 {
                        return cmp < 0 ? -1 : 1
                    }
                }
                lhs.offset += step
                rhs.offset += step
            }
        }
    }

    // MARK: - Query Parsing

    static func parseQueryComponents(_ query: SearchQuery) -> ParsedQueryComponents {
        var rawTerms: [String] = []
        var extensions: Set<String> = []

        for rawExt in query.extensionFilters {
            addExtensions(from: rawExt, into: &extensions)
        }

        for rawToken in query.rawText.split(whereSeparator: { $0.isWhitespace }) {
            let token = String(rawToken)
            if token.count >= 4, token.prefix(4).lowercased() == "ext:" {
                let extPart = String(token.dropFirst(4))
                addExtensions(from: extPart, into: &extensions)
                continue
            }

            let normalized = StringNormalization.precomposedLower(token)
            guard !normalized.isEmpty else { continue }
            rawTerms.append(normalized)
        }

        return ParsedQueryComponents(rawTerms: rawTerms, allowedExtensions: extensions)
    }

    private static func parseQuery(_ query: SearchQuery) -> ParsedQuery {
        let components = parseQueryComponents(query)
        let terms = components.rawTerms.map { normalized -> ParsedTerm in
            let bytes = Array(normalized.utf8)
            let isASCII = bytes.allSatisfy { $0 < 0x80 }
            let containsSlash = bytes.contains(UInt8(ascii: "/"))
            let scalars = isASCII ? [] : normalized.unicodeScalars.map(\.value)
            return ParsedTerm(bytes: bytes, isASCII: isASCII, containsSlash: containsSlash, scalars: scalars)
        }
        return ParsedQuery(
            terms: terms,
            allowedExtensions: components.allowedExtensions,
            allowedExtensionsUTF8: UTF8ExtensionSet(components.allowedExtensions)
        )
    }

    private static func addExtensions(from raw: String, into set: inout Set<String>) {
        for piece in raw.split(separator: ",") {
            let cleaned = StringNormalization.normalizeExtension(String(piece))
            if !cleaned.isEmpty {
                set.insert(cleaned)
            }
        }
    }

    // MARK: - UTF-8 Buffer Scoring

    private static func scoreNameAndPinyin(
        needle: UnsafeBufferPointer<UInt8>,
        isASCII: Bool,
        needleScalars: [UInt32],
        nameBuffer: UnsafeBufferPointer<UInt8>,
        extByteCount: Int,
        initialsBuffer: UnsafeBufferPointer<UInt8>,
        fullBuffer: UnsafeBufferPointer<UInt8>
    ) -> (score: Double, kind: MatchKind)? {
        // Priorities 1, 2, 3 operate on nameLower
        if utf8Equals(nameBuffer, needle) {
            return (1000.0, .exactName)
        }

        if utf8HasPrefix(nameBuffer, needle) {
            let ratio = Double(needle.count) / Double(max(1, nameBuffer.count))
            var bonus = 0.0
            if extByteCount > 0 {
                if nameBuffer.count > extByteCount + 1,
                   needle.count == nameBuffer.count - extByteCount - 1 {
                    bonus = 40.0
                }
            }
            return (860.0 + 40.0 * ratio + bonus, .prefixName)
        }

        if let idx = utf8IndexOf(nameBuffer, needle) {
            let isBoundary = idx > 0 && isBoundaryByte(nameBuffer[idx - 1])
            let boundaryBonus = isBoundary ? 30.0 : 0.0
            let lengthRatio = Double(needle.count) / Double(max(1, nameBuffer.count))
            let positionRatio = 1.0 - (Double(idx) / Double(max(1, nameBuffer.count)))
            return (660.0 + boundaryBonus + 40.0 * lengthRatio + 30.0 * positionRatio, .substringName)
        }

        // Priority 4: Pinyin initials + hybrid ASCII/pinyin initials
        if !initialsBuffer.isEmpty {
            if utf8Equals(initialsBuffer, needle) {
                return (650.0, .pinyinInitials)
            }
            if utf8HasPrefix(initialsBuffer, needle) {
                let ratio = Double(needle.count) / Double(max(1, initialsBuffer.count))
                return (600.0 + 30.0 * ratio, .pinyinInitials)
            }
            if utf8IndexOf(initialsBuffer, needle) != nil {
                let ratio = Double(needle.count) / Double(max(1, initialsBuffer.count))
                return (560.0 + 20.0 * ratio, .pinyinInitials)
            }

            if isASCII && needle.count >= 3 && initialsBuffer.count >= 2 {
                let isHybrid = matchHybridASCIIAndPinyinInitials(
                    nameBuffer: nameBuffer,
                    extByteCount: extByteCount,
                    initialsBuffer: initialsBuffer,
                    needle: needle
                )
                if isHybrid {
                    return (575.0, .pinyinInitials)
                }
            }
        }

        // Priority 5: Pinyin full
        if !fullBuffer.isEmpty {
            if utf8Equals(fullBuffer, needle) {
                return (540.0, .pinyinFull)
            }
            if utf8HasPrefix(fullBuffer, needle) {
                let ratio = Double(needle.count) / Double(max(1, fullBuffer.count))
                return (500.0 + 25.0 * ratio, .pinyinFull)
            }
            if utf8IndexOf(fullBuffer, needle) != nil {
                let ratio = Double(needle.count) / Double(max(1, fullBuffer.count))
                return (460.0 + 20.0 * ratio, .pinyinFull)
            }
        }

        // Priority 6: Compact / boundary subsequence on nameLower
        if isASCII {
            if needle.count >= 2,
               let subseqScore = matchCompactSubsequence(nameBuffer: nameBuffer, needle: needle) {
                return (subseqScore, .substringName)
            }
        } else if needleScalars.count >= 2,
                  let subseqScore = matchCompactScalarSubsequence(nameBuffer: nameBuffer, needleScalars: needleScalars) {
            return (subseqScore, .substringName)
        }

        return nil
    }

    private static func scoreTerm(
        needle: UnsafeBufferPointer<UInt8>,
        isASCII: Bool,
        needleScalars: [UInt32],
        on entry: FileEntry
    ) -> (score: Double, kind: MatchKind, nameByteCount: Int)? {
        guard needle.count > 0 else { return nil }

        var nameByteCount = 0
        let extByteCount = entry.extLower.utf8.count
        let nameOrPinyinMatch: (score: Double, kind: MatchKind)? = withUTF8Buffer(entry.nameLower) { nameBuffer in
            nameByteCount = nameBuffer.count
            return withUTF8Buffer(entry.pinyinInitials) { initBuffer in
                withUTF8Buffer(entry.pinyinFull) { fullBuffer in
                    scoreNameAndPinyin(
                        needle: needle,
                        isASCII: isASCII,
                        needleScalars: needleScalars,
                        nameBuffer: nameBuffer,
                        extByteCount: extByteCount,
                        initialsBuffer: initBuffer,
                        fullBuffer: fullBuffer
                    )
                }
            }
        }

        if let nameOrPinyinMatch {
            return (nameOrPinyinMatch.score, nameOrPinyinMatch.kind, nameByteCount)
        }

        // Priority 7: Path substring match
        let pathTarget = entry.relativePathLower ?? entry.pathLower
        let pathMatch: (score: Double, kind: MatchKind)? = withUTF8Buffer(pathTarget) { pathBuffer in
            if let idx = utf8IndexOf(pathBuffer, needle) {
                let posRatio = Double(idx) / Double(max(1, pathBuffer.count))
                let lenRatio = Double(needle.count) / Double(max(1, pathBuffer.count))
                return (220.0 + 40.0 * posRatio + 20.0 * lenRatio, .pathMatch)
            }
            return nil
        }

        if let pathMatch {
            return (pathMatch.score, pathMatch.kind, nameByteCount)
        }
        return nil
    }

    // MARK: - Hybrid & Subsequence Matchers

    private static func matchHybridASCIIAndPinyinInitials(
        nameBuffer: UnsafeBufferPointer<UInt8>,
        extByteCount: Int,
        initialsBuffer: UnsafeBufferPointer<UInt8>,
        needle: UnsafeBufferPointer<UInt8>
    ) -> Bool {
        // Case A: leading ASCII run in nameBuffer (e.g. "anything" in "Anything设计规范")
        // followed by pinyin initials suffix (e.g. "sjgf")
        var asciiPrefixMatchCount = 0
        var nameIdx = 0
        var hitNonASCII = false

        while nameIdx < nameBuffer.count {
            let b = nameBuffer[nameIdx]
            if b >= 0x80 {
                hitNonASCII = true
                break
            }
            if isSeparatorByte(b) {
                nameIdx += 1
                continue
            }
            if isASCIIAlphanumeric(b) {
                if asciiPrefixMatchCount < needle.count && needle[asciiPrefixMatchCount] == b {
                    asciiPrefixMatchCount += 1
                    nameIdx += 1
                } else {
                    break
                }
            } else {
                break
            }
        }

        if hitNonASCII && asciiPrefixMatchCount >= 2 && asciiPrefixMatchCount < needle.count {
            let remainingCount = needle.count - asciiPrefixMatchCount
            if let base = needle.baseAddress {
                let rest = UnsafeBufferPointer(start: base.advanced(by: asciiPrefixMatchCount), count: remainingCount)
                if utf8IndexOf(initialsBuffer, rest) != nil {
                    return true
                }
            }
        }

        // Case B: pinyin initials prefix (e.g. "xmxqwd" in "xmxqwdv2m")
        // followed by trailing ASCII/digit/extension suffix (e.g. "v2md" in "项目需求文档_v2.md",
        // or stem suffix "live" in "动态文档_live.md")
        if matchHybridTail(
            nameBuffer: nameBuffer,
            endIndex: nameBuffer.count,
            initialsBuffer: initialsBuffer,
            needle: needle
        ) {
            return true
        }

        if extByteCount > 0 {
            let dotIndex = nameBuffer.count - extByteCount - 1
            if dotIndex > 0, nameBuffer[dotIndex] == UInt8(ascii: ".") {
                if matchHybridTail(
                    nameBuffer: nameBuffer,
                    endIndex: dotIndex,
                    initialsBuffer: initialsBuffer,
                    needle: needle
                ) {
                    return true
                }
            }
        }

        return false
    }

    private static func matchHybridTail(
        nameBuffer: UnsafeBufferPointer<UInt8>,
        endIndex: Int,
        initialsBuffer: UnsafeBufferPointer<UInt8>,
        needle: UnsafeBufferPointer<UInt8>
    ) -> Bool {
        var tailIdx = endIndex - 1
        var needleTailIdx = needle.count - 1
        var matchedTailBytes = 0
        var tailHitNonASCII = false

        while tailIdx >= 0 {
            let b = nameBuffer[tailIdx]
            if b >= 0x80 {
                tailHitNonASCII = true
                break
            }
            if isSeparatorByte(b) {
                tailIdx -= 1
                continue
            }
            if isASCIIAlphanumeric(b) {
                if needleTailIdx >= 0 && needle[needleTailIdx] == b {
                    matchedTailBytes += 1
                    needleTailIdx -= 1
                    tailIdx -= 1
                } else {
                    break
                }
            } else {
                break
            }
        }

        if tailHitNonASCII && matchedTailBytes >= 1 {
            let prefixLen = needle.count - matchedTailBytes
            if prefixLen >= 1, let base = needle.baseAddress {
                let prefixSlice = UnsafeBufferPointer(start: base, count: prefixLen)
                if utf8HasPrefix(initialsBuffer, prefixSlice) {
                    return true
                }
            }
        }

        return false
    }

    private static func matchCompactSubsequence(
        nameBuffer: UnsafeBufferPointer<UInt8>,
        needle: UnsafeBufferPointer<UInt8>
    ) -> Double? {
        let hCount = nameBuffer.count
        let nCount = needle.count
        guard nCount > 0, hCount >= nCount,
              let hBase = nameBuffer.baseAddress,
              let nBase = needle.baseAddress else {
            return nil
        }

        let firstSearchLen = hCount - nCount + 1
        guard let firstPtr = memchr(hBase, Int32(nBase[0]), firstSearchLen) else {
            return nil
        }

        let firstMatch = UnsafeRawPointer(firstPtr) - UnsafeRawPointer(hBase)
        var lastMatch = firstMatch
        var boundaryHits = (firstMatch == 0 || isBoundaryByte(hBase[firstMatch - 1])) ? 1 : 0
        var hIdx = firstMatch + 1
        var nIdx = 1

        while nIdx < nCount {
            let remainingAfter = nCount - nIdx - 1
            let searchLen = hCount - hIdx - remainingAfter
            guard searchLen > 0,
                  let foundPtr = memchr(hBase.advanced(by: hIdx), Int32(nBase[nIdx]), searchLen) else {
                return nil
            }
            let matchIdx = UnsafeRawPointer(foundPtr) - UnsafeRawPointer(hBase)
            if isBoundaryByte(hBase[matchIdx - 1]) {
                boundaryHits += 1
            }
            lastMatch = matchIdx
            hIdx = matchIdx + 1
            nIdx += 1
        }

        let span = lastMatch - firstMatch + 1
        guard span <= nCount * 3 || boundaryHits * 2 >= nCount else {
            return nil
        }

        let compactness = Double(nCount) / Double(max(1, span))
        return 320.0 + 70.0 * compactness
    }

    private static func matchCompactScalarSubsequence(
        nameBuffer: UnsafeBufferPointer<UInt8>,
        needleScalars: [UInt32]
    ) -> Double? {
        let nCount = needleScalars.count
        guard nCount >= 2, !nameBuffer.isEmpty else {
            return nil
        }

        var byteIndex = 0
        var scalarIndex = 0
        var nIdx = 0
        var firstMatchScalar = 0
        var lastMatchScalar = 0
        var boundaryHits = 0

        while byteIndex < nameBuffer.count, nIdx < nCount {
            let scalarStartByte = byteIndex
            guard let scalar = nextUTF8Scalar(in: nameBuffer, index: &byteIndex) else {
                break
            }
            if scalar == needleScalars[nIdx] {
                if nIdx == 0 {
                    firstMatchScalar = scalarIndex
                }
                lastMatchScalar = scalarIndex
                if scalarStartByte == 0 || isBoundaryByte(nameBuffer[scalarStartByte - 1]) {
                    boundaryHits += 1
                }
                nIdx += 1
            }
            scalarIndex += 1
        }

        guard nIdx == nCount else {
            return nil
        }

        let span = lastMatchScalar - firstMatchScalar + 1
        guard span <= nCount * 3 || boundaryHits * 2 >= nCount else {
            return nil
        }

        let compactness = Double(nCount) / Double(max(1, span))
        return 320.0 + 70.0 * compactness
    }

    @inline(__always)
    private static func nextUTF8Scalar(
        in buffer: UnsafeBufferPointer<UInt8>,
        index: inout Int
    ) -> UInt32? {
        guard index < buffer.count else { return nil }
        let b0 = buffer[index]
        if b0 < 0x80 {
            index += 1
            return UInt32(b0)
        }
        if (b0 & 0xE0) == 0xC0, index + 1 < buffer.count {
            let b1 = buffer[index + 1]
            if (b1 & 0xC0) == 0x80 {
                index += 2
                return (UInt32(b0 & 0x1F) << 6) | UInt32(b1 & 0x3F)
            }
        } else if (b0 & 0xF0) == 0xE0, index + 2 < buffer.count {
            let b1 = buffer[index + 1]
            let b2 = buffer[index + 2]
            if (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80 {
                index += 3
                return (UInt32(b0 & 0x0F) << 12) | (UInt32(b1 & 0x3F) << 6) | UInt32(b2 & 0x3F)
            }
        } else if (b0 & 0xF8) == 0xF0, index + 3 < buffer.count {
            let b1 = buffer[index + 1]
            let b2 = buffer[index + 2]
            let b3 = buffer[index + 3]
            if (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80, (b3 & 0xC0) == 0x80 {
                index += 4
                return (UInt32(b0 & 0x07) << 18)
                    | (UInt32(b1 & 0x3F) << 12)
                    | (UInt32(b2 & 0x3F) << 6)
                    | UInt32(b3 & 0x3F)
            }
        }
        index += 1
        return 0xFFFD
    }

    // MARK: - Low-Level UTF-8 Primitives

    @inline(__always)
    private static func withUTF8Buffer<T>(_ string: String, _ body: (UnsafeBufferPointer<UInt8>) -> T) -> T {
        var mutable = string
        return mutable.withUTF8(body)
    }

    @inline(__always)
    private static func utf8Equals(_ a: UnsafeBufferPointer<UInt8>, _ b: UnsafeBufferPointer<UInt8>) -> Bool {
        let count = a.count
        guard count == b.count else { return false }
        if count == 0 { return true }
        guard let aBase = a.baseAddress, let bBase = b.baseAddress else { return false }
        return memcmp(aBase, bBase, count) == 0
    }

    @inline(__always)
    private static func utf8HasPrefix(_ haystack: UnsafeBufferPointer<UInt8>, _ prefix: UnsafeBufferPointer<UInt8>) -> Bool {
        let prefixCount = prefix.count
        guard haystack.count >= prefixCount else { return false }
        if prefixCount == 0 { return true }
        guard let hBase = haystack.baseAddress, let pBase = prefix.baseAddress else { return false }
        return memcmp(hBase, pBase, prefixCount) == 0
    }

    @inline(__always)
    private static func utf8IndexOf(_ haystack: UnsafeBufferPointer<UInt8>, _ needle: UnsafeBufferPointer<UInt8>) -> Int? {
        let nCount = needle.count
        let hCount = haystack.count
        guard nCount > 0, hCount >= nCount,
              let hBase = haystack.baseAddress,
              let nBase = needle.baseAddress else {
            return nil
        }

        if nCount == 1 {
            guard let found = memchr(hBase, Int32(nBase[0]), hCount) else {
                return nil
            }
            return UnsafeRawPointer(found) - UnsafeRawPointer(hBase)
        }

        guard let found = memmem(hBase, hCount, nBase, nCount) else {
            return nil
        }
        return UnsafeRawPointer(found) - UnsafeRawPointer(hBase)
    }

    @inline(__always)
    private static func isBoundaryByte(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: "/")
            || byte == UInt8(ascii: "_")
            || byte == UInt8(ascii: "-")
            || byte == UInt8(ascii: ".")
            || byte == UInt8(ascii: " ")
    }

    @inline(__always)
    private static func isSeparatorByte(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: "_")
            || byte == UInt8(ascii: "-")
            || byte == UInt8(ascii: ".")
            || byte == UInt8(ascii: " ")
    }

    @inline(__always)
    private static func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
            || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
    }
}
