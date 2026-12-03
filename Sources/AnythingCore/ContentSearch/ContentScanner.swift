import Darwin
import Foundation
import PDFKit

public struct ContentScanner: Sendable {
    typealias DatalessOverride = @Sendable (_ path: String) -> Bool?

    public static let defaultMaxFileSizeBytes: UInt64 = 10 * 1024 * 1024
    public static let defaultMaxConcurrency: Int = min(
        max(2, ProcessInfo.processInfo.activeProcessorCount),
        8
    )

    private static let datalessFlag: UInt32 = UInt32(bitPattern: SF_DATALESS)
    private static let textPrefixReadSize = 8192
    private static let pdfHeaderReadSize = 1024
    private static let pdfMagic = Data("%PDF-".utf8)
    private static let gb18030Encoding = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
    )

    private let maxFileSizeBytes: UInt64
    private let maxConcurrency: Int
    private let datalessOverride: DatalessOverride?

    public init() {
        self.maxFileSizeBytes = Self.defaultMaxFileSizeBytes
        self.maxConcurrency = Self.defaultMaxConcurrency
        self.datalessOverride = nil
    }

    init(
        maxFileSizeBytes: UInt64,
        maxConcurrency: Int,
        datalessOverride: DatalessOverride?
    ) {
        self.maxFileSizeBytes = maxFileSizeBytes
        self.maxConcurrency = max(1, maxConcurrency)
        self.datalessOverride = datalessOverride
    }

    public func scan(
        entries: [FileEntry],
        query: String,
        maxResults: Int,
        sortMode: SearchSortMode = .relevance,
        foldersOnTop: Bool = false
    ) async -> [SearchResult] {
        guard !Task.isCancelled, maxResults > 0 else { return [] }

        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return [] }

        let phrase = StringNormalization.precomposed(trimmedQuery)
        let terms = phrase.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !terms.isEmpty else { return [] }

        let maxBytes = maxFileSizeBytes
        let candidates = entries.filter { entry in
            !entry.isDirectory
                && !entry.isDataless
                && entry.size <= maxBytes
                && SupportedContentTypes.category(for: entry) != nil
        }

        guard !candidates.isEmpty, !Task.isCancelled else { return [] }

        let concurrency = max(1, maxConcurrency)
        let compactionThreshold = max(maxResults * 4, 256)
        let datalessHook = datalessOverride

        var results = await withTaskGroup(of: SearchResult?.self, returning: [SearchResult].self) { group in
            var iterator = candidates.makeIterator()
            var inFlight = 0

            while inFlight < concurrency, !Task.isCancelled, let entry = iterator.next() {
                inFlight += 1
                group.addTask(priority: .userInitiated) {
                    Self.scanEntry(
                        entry,
                        phrase: phrase,
                        terms: terms,
                        maxFileSizeBytes: maxBytes,
                        datalessOverride: datalessHook
                    )
                }
            }

            var collected: [SearchResult] = []
            collected.reserveCapacity(min(candidates.count, maxResults))

            while let result = await group.next() {
                if Task.isCancelled {
                    group.cancelAll()
                    return []
                }

                if let result {
                    collected.append(result)
                    if collected.count >= compactionThreshold {
                        Self.sortResults(&collected, sortMode: sortMode, foldersOnTop: foldersOnTop)
                        if collected.count > maxResults {
                            collected.removeSubrange(maxResults...)
                        }
                    }
                }

                if !Task.isCancelled, let nextEntry = iterator.next() {
                    group.addTask(priority: .userInitiated) {
                        Self.scanEntry(
                            nextEntry,
                            phrase: phrase,
                            terms: terms,
                            maxFileSizeBytes: maxBytes,
                            datalessOverride: datalessHook
                        )
                    }
                }
            }

            return collected
        }

        guard !Task.isCancelled else { return [] }

        Self.sortResults(&results, sortMode: sortMode, foldersOnTop: foldersOnTop)

        if results.count > maxResults {
            return Array(results.prefix(maxResults))
        }
        return results
    }

    private static func sortResults(
        _ results: inout [SearchResult],
        sortMode: SearchSortMode,
        foldersOnTop: Bool
    ) {
        results.sort { lhs, rhs in
            SearchScorer.compareResults(lhs, rhs, sortMode: sortMode, foldersOnTop: foldersOnTop)
        }
    }

    // MARK: - Per-Entry Safe Scan

    private static func scanEntry(
        _ entry: FileEntry,
        phrase: String,
        terms: [String],
        maxFileSizeBytes: UInt64,
        datalessOverride: DatalessOverride?
    ) -> SearchResult? {
        autoreleasepool {
            if Task.isCancelled { return nil }
            guard let category = SupportedContentTypes.category(for: entry) else { return nil }

            // Pre-open dataless and metadata safety checks (zero file content reads)
            if datalessOverride?(entry.path) == true {
                return nil
            }

            var st = stat()
            guard Darwin.lstat(entry.path, &st) == 0 else { return nil }
            guard (st.st_mode & S_IFMT) == S_IFREG else { return nil }
            guard (st.st_flags & datalessFlag) == 0 else { return nil }

            let actualSize = st.st_size > 0 ? UInt64(st.st_size) : 0
            guard actualSize > 0, actualSize <= maxFileSizeBytes else { return nil }

            let fileURL = URL(fileURLWithPath: entry.path)
            let resourceValues = try? fileURL.resourceValues(
                forKeys: [.isDirectoryKey, .ubiquitousItemDownloadingStatusKey]
            )
            guard resourceValues?.isDirectory != true,
                  resourceValues?.ubiquitousItemDownloadingStatus != .notDownloaded else {
                return nil
            }

            if Task.isCancelled { return nil }

            switch category {
            case .pdf:
                return scanPDF(entry: entry, fileURL: fileURL, phrase: phrase, terms: terms)
            case .plainText, .sourceCode, .markdown, .json:
                return scanTextFile(
                    entry: entry,
                    phrase: phrase,
                    terms: terms,
                    maxFileSizeBytes: maxFileSizeBytes
                )
            }
        }
    }

    // MARK: - Text Scanning

    private static func scanTextFile(
        entry: FileEntry,
        phrase: String,
        terms: [String],
        maxFileSizeBytes: UInt64
    ) -> SearchResult? {
        guard let handle = FileHandle(forReadingAtPath: entry.path) else { return nil }
        defer { try? handle.close() }

        guard let prefix = try? handle.read(upToCount: textPrefixReadSize), !prefix.isEmpty else {
            return nil
        }

        let maxIntBytes = Int(maxFileSizeBytes)
        guard prefix.count <= maxIntBytes else {
            return nil
        }

        let isUTF32LEBOM = prefix.count >= 4
            && prefix[0] == 0xFF
            && prefix[1] == 0xFE
            && prefix[2] == 0x00
            && prefix[3] == 0x00
        let hasUTF16LEBOM = prefix.count >= 2
            && prefix[0] == 0xFF
            && prefix[1] == 0xFE
            && !isUTF32LEBOM
        let hasUTF16BEBOM = prefix.count >= 2 && prefix[0] == 0xFE && prefix[1] == 0xFF
        let hasUTF16BOM = hasUTF16LEBOM || hasUTF16BEBOM

        if !hasUTF16BOM && containsNulByte(prefix) {
            return nil
        }

        if Task.isCancelled { return nil }

        var data = prefix
        let remainingLimit = max(0, maxIntBytes - prefix.count)

        if prefix.count == textPrefixReadSize {
            if let remaining = try? handle.read(upToCount: remainingLimit + 1), !remaining.isEmpty {
                if prefix.count + remaining.count > maxIntBytes {
                    return nil
                }
                if !hasUTF16BOM && containsNulByte(remaining) {
                    return nil
                }
                data.append(remaining)
            }
        }

        if Task.isCancelled { return nil }

        guard let decodedText = decodeText(
            data,
            hasUTF16LEBOM: hasUTF16LEBOM,
            hasUTF16BEBOM: hasUTF16BEBOM
        ), !decodedText.isEmpty else {
            return nil
        }

        if Task.isCancelled { return nil }

        if let phraseRange = decodedText.range(of: phrase, options: [.caseInsensitive]) {
            let line = lineNumber(in: decodedText, upTo: phraseRange.lowerBound)
            let snippet = makeSnippet(in: decodedText, around: phraseRange)
            let positionBonus = 100.0 / Double(max(1, line))
            return SearchResult(
                entry: entry,
                score: 900.0 + positionBonus,
                matchedSnippet: snippet,
                matchKind: .contentMatch,
                contentSnippet: ContentMatchSnippet(
                    lineNumber: line,
                    pageNumber: nil,
                    snippet: snippet
                )
            )
        }

        guard terms.count > 1 else { return nil }

        var earliestRange: Range<String.Index>?
        for term in terms {
            if Task.isCancelled { return nil }
            guard let termRange = decodedText.range(of: term, options: [.caseInsensitive]) else {
                return nil
            }
            if let currentEarliest = earliestRange {
                if termRange.lowerBound < currentEarliest.lowerBound {
                    earliestRange = termRange
                }
            } else {
                earliestRange = termRange
            }
        }

        guard let anchorRange = earliestRange else { return nil }
        let line = lineNumber(in: decodedText, upTo: anchorRange.lowerBound)
        let snippet = makeSnippet(in: decodedText, around: anchorRange)
        let positionBonus = 60.0 / Double(max(1, line))

        return SearchResult(
            entry: entry,
            score: 700.0 + positionBonus,
            matchedSnippet: snippet,
            matchKind: .contentMatch,
            contentSnippet: ContentMatchSnippet(
                lineNumber: line,
                pageNumber: nil,
                snippet: snippet
            )
        )
    }

    private static func decodeText(
        _ data: Data,
        hasUTF16LEBOM: Bool,
        hasUTF16BEBOM: Bool
    ) -> String? {
        if hasUTF16LEBOM {
            guard let decoded = String(data: data.subdata(in: 2..<data.count), encoding: .utf16LittleEndian),
                  !decoded.utf8.contains(0) else {
                return nil
            }
            return decoded
        }
        if hasUTF16BEBOM {
            guard let decoded = String(data: data.subdata(in: 2..<data.count), encoding: .utf16BigEndian),
                  !decoded.utf8.contains(0) else {
                return nil
            }
            return decoded
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }

        let lossyUTF8 = String(decoding: data, as: UTF8.self)
        var validNonASCII = 0
        var replacements = 0
        for scalar in lossyUTF8.unicodeScalars where scalar.value >= 0x80 {
            if scalar.value == 0xFFFD {
                replacements += 1
            } else {
                validNonASCII += 1
            }
        }
        if validNonASCII > replacements * 4 {
            return lossyUTF8
        }

        var converted: NSString?
        let encoding = NSString.stringEncoding(
            for: data,
            encodingOptions: [
                .suggestedEncodingsKey: [
                    gb18030Encoding.rawValue,
                    String.Encoding.windowsCP1252.rawValue,
                    String.Encoding.isoLatin1.rawValue
                ]
            ],
            convertedString: &converted,
            usedLossyConversion: nil
        )
        if encoding != 0, let decoded = converted as String? {
            return decoded
        }
        return lossyUTF8
    }

    // MARK: - PDF Scanning

    private static func scanPDF(
        entry: FileEntry,
        fileURL: URL,
        phrase: String,
        terms: [String]
    ) -> SearchResult? {
        guard let handle = FileHandle(forReadingAtPath: entry.path) else { return nil }
        let header = try? handle.read(upToCount: pdfHeaderReadSize)
        try? handle.close()

        guard let header, header.range(of: pdfMagic) != nil else {
            return nil
        }

        if Task.isCancelled { return nil }

        guard let document = PDFDocument(url: fileURL), !document.isLocked else {
            return nil
        }

        let pageCount = document.pageCount
        guard pageCount > 0 else { return nil }

        var matchedTermsAcrossPages = Array(repeating: false, count: terms.count)
        var samePageMatch: (pageNumber: Int, snippet: String)?
        var firstCrossPageMatch: (pageNumber: Int, snippet: String)?

        for pageIndex in 0..<pageCount {
            if Task.isCancelled { return nil }

            guard let page = document.page(at: pageIndex),
                  let pageText = page.string,
                  !pageText.isEmpty else {
                continue
            }

            let oneBasedPage = pageIndex + 1

            if let phraseRange = pageText.range(of: phrase, options: [.caseInsensitive]) {
                let snippet = makeSnippet(in: pageText, around: phraseRange)
                let pageBonus = 100.0 / Double(oneBasedPage)
                return SearchResult(
                    entry: entry,
                    score: 900.0 + pageBonus,
                    matchedSnippet: snippet,
                    matchKind: .contentMatch,
                    contentSnippet: ContentMatchSnippet(
                        lineNumber: nil,
                        pageNumber: oneBasedPage,
                        snippet: snippet
                    )
                )
            }

            if terms.count > 1 {
                var pageMatchedCount = 0
                var earliestRangeOnPage: Range<String.Index>?

                for (idx, term) in terms.enumerated() {
                    if let termRange = pageText.range(of: term, options: [.caseInsensitive]) {
                        matchedTermsAcrossPages[idx] = true
                        pageMatchedCount += 1
                        if let currentEarliest = earliestRangeOnPage {
                            if termRange.lowerBound < currentEarliest.lowerBound {
                                earliestRangeOnPage = termRange
                            }
                        } else {
                            earliestRangeOnPage = termRange
                        }
                    }
                }

                if let anchorRange = earliestRangeOnPage {
                    if firstCrossPageMatch == nil {
                        firstCrossPageMatch = (
                            pageNumber: oneBasedPage,
                            snippet: makeSnippet(in: pageText, around: anchorRange)
                        )
                    }
                    if pageMatchedCount == terms.count && samePageMatch == nil {
                        samePageMatch = (
                            pageNumber: oneBasedPage,
                            snippet: makeSnippet(in: pageText, around: anchorRange)
                        )
                    }
                }
            }
        }

        if Task.isCancelled { return nil }

        if let samePageMatch {
            let pageBonus = 80.0 / Double(samePageMatch.pageNumber)
            return SearchResult(
                entry: entry,
                score: 800.0 + pageBonus,
                matchedSnippet: samePageMatch.snippet,
                matchKind: .contentMatch,
                contentSnippet: ContentMatchSnippet(
                    lineNumber: nil,
                    pageNumber: samePageMatch.pageNumber,
                    snippet: samePageMatch.snippet
                )
            )
        }

        if terms.count > 1,
           matchedTermsAcrossPages.allSatisfy({ $0 }),
           let crossMatch = firstCrossPageMatch {
            let pageBonus = 60.0 / Double(crossMatch.pageNumber)
            return SearchResult(
                entry: entry,
                score: 700.0 + pageBonus,
                matchedSnippet: crossMatch.snippet,
                matchKind: .contentMatch,
                contentSnippet: ContentMatchSnippet(
                    lineNumber: nil,
                    pageNumber: crossMatch.pageNumber,
                    snippet: crossMatch.snippet
                )
            )
        }

        return nil
    }

    // MARK: - Helpers

    private static func containsNulByte(_ data: Data) -> Bool {
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress, !rawBuffer.isEmpty else {
                return false
            }
            return memchr(baseAddress, 0, rawBuffer.count) != nil
        }
    }

    private static func lineNumber(in text: String, upTo index: String.Index) -> Int {
        var count = 1
        for byte in text.utf8[..<index] where byte == UInt8(ascii: "\n") {
            count += 1
        }
        return count
    }

    private static func makeSnippet(in text: String, around range: Range<String.Index>) -> String {
        let start = text.index(range.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 80, limitedBy: text.endIndex) ?? text.endIndex

        let rawSlice = String(text[start..<end])
        let collapsed = rawSlice
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let prefix = start > text.startIndex ? "..." : ""
        let suffix = end < text.endIndex ? "..." : ""
        return "\(prefix)\(collapsed)\(suffix)"
    }
}
