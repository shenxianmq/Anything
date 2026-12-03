import Foundation

public struct FileEntry: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let nameLower: String
    public var pathLower: String { StringNormalization.precomposedLower(path) }
    public let relativePathLower: String?
    public let extLower: String
    public let pinyinInitials: String
    public let pinyinFull: String
    public let isDirectory: Bool
    public let isHidden: Bool
    public let size: UInt64
    public let modifiedAt: TimeInterval
    public let isDataless: Bool

    public init(
        id: String? = nil,
        path: String,
        name: String,
        nameLower: String? = nil,
        pathLower: String? = nil,
        extLower: String? = nil,
        pinyinInitials: String = "",
        pinyinFull: String = "",
        isDirectory: Bool = false,
        isHidden: Bool = false,
        size: UInt64 = 0,
        modifiedAt: TimeInterval = 0,
        isDataless: Bool = false,
        relativePathLower: String? = nil
    ) {
        _ = id
        _ = pathLower
        let normalizedPath = URL(fileURLWithPath: path).standardized.path
        let resolvedNameLower = nameLower ?? StringNormalization.precomposedLower(name)
        self.path = normalizedPath
        self.name = name
        self.nameLower = resolvedNameLower
        self.relativePathLower = relativePathLower
        if let extLower {
            self.extLower = extLower
        } else if isDirectory {
            self.extLower = ""
        } else {
            self.extLower = DirectoryScanner.pathExtensionLower(from: resolvedNameLower)
        }
        self.pinyinInitials = pinyinInitials
        self.pinyinFull = pinyinFull
        self.isDirectory = isDirectory
        self.isHidden = isHidden
        self.size = size
        self.modifiedAt = modifiedAt
        self.isDataless = isDataless
    }

    init(
        normalizedPath: String,
        name: String,
        nameLower: String,
        extLower: String,
        pinyinInitials: String,
        pinyinFull: String,
        isDirectory: Bool,
        isHidden: Bool,
        size: UInt64,
        modifiedAt: TimeInterval,
        isDataless: Bool,
        relativePathLower: String?
    ) {
        self.path = normalizedPath
        self.name = name
        self.nameLower = nameLower
        self.relativePathLower = relativePathLower
        self.extLower = extLower
        self.pinyinInitials = pinyinInitials
        self.pinyinFull = pinyinFull
        self.isDirectory = isDirectory
        self.isHidden = isHidden
        self.size = size
        self.modifiedAt = modifiedAt
        self.isDataless = isDataless
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case path
        case name
        case nameLower
        case pathLower
        case relativePathLower
        case extLower
        case pinyinInitials
        case pinyinFull
        case isDirectory
        case isHidden
        case size
        case modifiedAt
        case isDataless
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedPath = try container.decode(String.self, forKey: .path)
        let decodedName = try container.decode(String.self, forKey: .name)
        let resolvedNameLower = try container.decodeIfPresent(String.self, forKey: .nameLower)
            ?? StringNormalization.precomposedLower(decodedName)
        let decodedIsDirectory = try container.decode(Bool.self, forKey: .isDirectory)

        self.path = decodedPath
        self.name = decodedName
        self.nameLower = resolvedNameLower
        self.relativePathLower = try container.decodeIfPresent(String.self, forKey: .relativePathLower)
        if let decodedExt = try container.decodeIfPresent(String.self, forKey: .extLower) {
            self.extLower = decodedExt
        } else if decodedIsDirectory {
            self.extLower = ""
        } else {
            self.extLower = DirectoryScanner.pathExtensionLower(from: resolvedNameLower)
        }
        self.pinyinInitials = try container.decodeIfPresent(String.self, forKey: .pinyinInitials) ?? ""
        self.pinyinFull = try container.decodeIfPresent(String.self, forKey: .pinyinFull) ?? ""
        self.isDirectory = decodedIsDirectory
        self.isHidden = try container.decode(Bool.self, forKey: .isHidden)
        self.size = try container.decode(UInt64.self, forKey: .size)
        self.modifiedAt = try container.decode(TimeInterval.self, forKey: .modifiedAt)
        self.isDataless = try container.decode(Bool.self, forKey: .isDataless)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(path, forKey: .path)
        try container.encode(name, forKey: .name)
        try container.encode(nameLower, forKey: .nameLower)
        try container.encode(pathLower, forKey: .pathLower)
        try container.encodeIfPresent(relativePathLower, forKey: .relativePathLower)
        try container.encode(extLower, forKey: .extLower)
        try container.encode(pinyinInitials, forKey: .pinyinInitials)
        try container.encode(pinyinFull, forKey: .pinyinFull)
        try container.encode(isDirectory, forKey: .isDirectory)
        try container.encode(isHidden, forKey: .isHidden)
        try container.encode(size, forKey: .size)
        try container.encode(modifiedAt, forKey: .modifiedAt)
        try container.encode(isDataless, forKey: .isDataless)
    }
}

public enum EntryKindFilter: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case all
    case folders
    case files

    public var displayTitle: String {
        switch self {
        case .all:
            return "全部"
        case .folders:
            return "文件夹"
        case .files:
            return "文件"
        }
    }

    @inline(__always)
    public func matches(isDirectory: Bool) -> Bool {
        switch self {
        case .all:
            return true
        case .folders:
            return isDirectory
        case .files:
            return !isDirectory
        }
    }
}

public enum SearchSortMode: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case relevance
    case modifiedDate
    case fileSize

    public var displayTitle: String {
        switch self {
        case .relevance:
            return "相关度"
        case .modifiedDate:
            return "最近修改"
        case .fileSize:
            return "文件大小"
        }
    }
}

public struct SearchQuery: Sendable, Equatable {
    public var rawText: String
    public var extensionFilters: [String]
    public var includeHidden: Bool
    public var searchContent: Bool
    public var maxResults: Int
    public var kindFilter: EntryKindFilter
    public var sortMode: SearchSortMode
    public var foldersOnTop: Bool

    public init(
        rawText: String = "",
        extensionFilters: [String] = [],
        includeHidden: Bool = false,
        searchContent: Bool = false,
        maxResults: Int = 100,
        kindFilter: EntryKindFilter = .all,
        sortMode: SearchSortMode = .relevance,
        foldersOnTop: Bool = false
    ) {
        self.rawText = rawText
        self.extensionFilters = extensionFilters
        self.includeHidden = includeHidden
        self.searchContent = searchContent
        self.maxResults = maxResults
        self.kindFilter = kindFilter
        self.sortMode = sortMode
        self.foldersOnTop = foldersOnTop
    }
}

public enum MatchKind: String, Codable, Sendable, Equatable, CaseIterable {
    case exactName
    case prefixName
    case substringName
    case pinyinInitials
    case pinyinFull
    case pathMatch
    case contentMatch
    case extensionOnly
}

public struct ContentMatchSnippet: Codable, Sendable, Equatable, Hashable {
    public let lineNumber: Int?
    public let pageNumber: Int?
    public let snippet: String

    public init(
        lineNumber: Int? = nil,
        pageNumber: Int? = nil,
        snippet: String
    ) {
        self.lineNumber = lineNumber
        self.pageNumber = pageNumber
        self.snippet = snippet
    }
}

public struct SearchResult: Sendable, Equatable, Identifiable {
    public let id: String
    public let entry: FileEntry
    public let score: Double
    public let matchedSnippet: String?
    public let matchKind: MatchKind
    public let contentSnippet: ContentMatchSnippet?

    public init(
        id: String? = nil,
        entry: FileEntry,
        score: Double,
        matchedSnippet: String? = nil,
        matchKind: MatchKind,
        contentSnippet: ContentMatchSnippet? = nil
    ) {
        self.id = id ?? entry.id
        self.entry = entry
        self.score = score
        self.matchedSnippet = matchedSnippet
        self.matchKind = matchKind
        self.contentSnippet = contentSnippet
    }
}

public enum SupportedContentCategory: String, Codable, Sendable, CaseIterable {
    case plainText
    case sourceCode
    case markdown
    case json
    case pdf
}

public protocol FileIndexManaging: Sendable {
    func updateConfiguration(folders: [IndexedFolder], exclusions: ExclusionRules) async
    func rebuildIndex() async
    func refreshFolder(_ folder: IndexedFolder) async
    func search(_ query: SearchQuery) async -> [SearchResult]
    func browsePath(_ query: SearchQuery) async -> PathBrowseResponse?
    func searchContent(_ query: SearchQuery) async -> [SearchResult]
    func entryCount() async -> Int
    func recordFileOpen(path: String) async
}

public extension FileIndexManaging {
    func recordFileOpen(path: String) async {}

    func browsePath(_ query: SearchQuery) async -> PathBrowseResponse? {
        guard PathBrowser.isPathQuery(query.rawText) else { return nil }
        return PathBrowser.browse(query: query)
    }
}
