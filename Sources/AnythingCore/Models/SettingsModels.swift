import Foundation

public struct IndexedFolder: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: UUID
    public var path: String
    public var displayName: String
    public var addedAt: Date

    public init(
        id: UUID = UUID(),
        path: String,
        displayName: String? = nil,
        addedAt: Date = Date()
    ) {
        let normalizedPath = Self.normalizePath(path)
        self.id = id
        self.path = normalizedPath

        let trimmedName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedName, !trimmedName.isEmpty {
            self.displayName = trimmedName
        } else if normalizedPath.isEmpty {
            self.displayName = ""
        } else {
            let component = URL(fileURLWithPath: normalizedPath).lastPathComponent
            self.displayName = component.isEmpty ? normalizedPath : component
        }
        self.addedAt = addedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case path
        case displayName
        case addedAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawPath = try container.decode(String.self, forKey: .path)
        let normalizedPath = Self.normalizePath(rawPath)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.path = normalizedPath
        let decodedName = try container.decodeIfPresent(String.self, forKey: .displayName)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let decodedName, !decodedName.isEmpty {
            self.displayName = decodedName
        } else if normalizedPath.isEmpty {
            self.displayName = ""
        } else {
            let component = URL(fileURLWithPath: normalizedPath).lastPathComponent
            self.displayName = component.isEmpty ? normalizedPath : component
        }
        self.addedAt = try container.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
    }

    public static func normalizePath(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardized.path
    }
}

public struct ExclusionRules: Codable, Sendable, Equatable, Hashable {
    public static let recommendedBuildExcludedFolders: [String] = [
        ".git", "node_modules", ".build", "build", "DerivedData",
        ".venv", "venv", "__pycache__", "target", "dist",
        ".next", ".nuxt", ".cache", ".pytest_cache", ".mypy_cache",
        ".e2e-tmp", "Pods"
    ]

    public var excludedFolders: [String]
    public var excludedFilenames: [String]
    public var excludedKeywords: [String]

    public init(
        excludedFolders: [String] = [],
        excludedFilenames: [String] = [],
        excludedKeywords: [String] = []
    ) {
        self.excludedFolders = excludedFolders
        self.excludedFilenames = excludedFilenames
        self.excludedKeywords = excludedKeywords
    }

    private enum CodingKeys: String, CodingKey {
        case excludedFolders
        case excludedFilenames
        case excludedKeywords
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.excludedFolders = try container.decodeIfPresent([String].self, forKey: .excludedFolders) ?? []
        self.excludedFilenames = try container.decodeIfPresent([String].self, forKey: .excludedFilenames) ?? []
        self.excludedKeywords = try container.decodeIfPresent([String].self, forKey: .excludedKeywords) ?? []
    }
}

public enum ThemeMode: String, Codable, Sendable, CaseIterable {
    case system
    case light
    case dark
}

public enum PanelLayoutMode: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case singleColumn
    case dualColumn

    public var displayTitle: String {
        switch self {
        case .singleColumn:
            return "单栏"
        case .dualColumn:
            return "双栏"
        }
    }
}

public enum ThemeAccent: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case purple
    case blue
    case gray

    public var displayTitle: String {
        switch self {
        case .purple:
            return "紫色"
        case .blue:
            return "蓝色"
        case .gray:
            return "灰色"
        }
    }
}

public struct HotKeySpec: Codable, Sendable, Equatable, Hashable {
    public var keyCode: UInt32
    public var modifiers: UInt32

    /// Default Option + Space (`kVK_Space = 49`, `optionKey = 2048`).
    public static let defaultOptionSpace = HotKeySpec(keyCode: 49, modifiers: 2048)

    public init(keyCode: UInt32 = 49, modifiers: UInt32 = 2048) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    private enum CodingKeys: String, CodingKey {
        case keyCode
        case modifiers
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.keyCode = try container.decodeIfPresent(UInt32.self, forKey: .keyCode) ?? Self.defaultOptionSpace.keyCode
        self.modifiers = try container.decodeIfPresent(UInt32.self, forKey: .modifiers) ?? Self.defaultOptionSpace.modifiers
    }
}

public struct SearchConfig: Codable, Sendable, Equatable {
    public static let defaultQuickExtensions: [String] = ["swift", "md", "json", "pdf", "txt"]
    public static let defaultLightPanelBorderWidth: Double = 1.5
    public static let defaultDarkPanelBorderWidth: Double = 0.8
    public static let panelBorderWidthRange: ClosedRange<Double> = 0.0...3.0
    public static let defaultLightPanelTransparency: Double = 0.40
    public static let defaultDarkPanelTransparency: Double = 0.40
    public static let panelTransparencyRange: ClosedRange<Double> = 0.0...1.0

    public var indexedFolders: [IndexedFolder]
    public var exclusions: ExclusionRules
    public var showHiddenFiles: Bool
    public var themeMode: ThemeMode
    public var hotKey: HotKeySpec
    public var launchAtLogin: Bool
    public var entryKindFilter: EntryKindFilter
    public var rememberLastQuery: Bool
    public var lastQuery: String
    public var layoutMode: PanelLayoutMode
    public var themeAccent: ThemeAccent
    public var sortMode: SearchSortMode
    public var foldersOnTop: Bool
    public var quickExtensions: [String]
    public var lightPanelBorderWidth: Double
    public var darkPanelBorderWidth: Double
    public var lightPanelTransparency: Double
    public var darkPanelTransparency: Double

    public static let `default` = SearchConfig()

    public static func clampPanelBorderWidth(_ value: Double, default fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        let clamped = min(max(value, panelBorderWidthRange.lowerBound), panelBorderWidthRange.upperBound)
        return (clamped * 100).rounded() / 100
    }

    public static func clampPanelTransparency(
        _ value: Double,
        default fallback: Double = defaultLightPanelTransparency
    ) -> Double {
        guard value.isFinite else { return fallback }
        let clamped = min(max(value, panelTransparencyRange.lowerBound), panelTransparencyRange.upperBound)
        return (clamped * 100).rounded() / 100
    }

    public static func normalizeQuickExtensionInput(_ raw: String) -> [String] {
        let delimiters = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，"))
        let pieces = raw.components(separatedBy: delimiters)
        return normalizeQuickExtensions(pieces)
    }

    public static func normalizeQuickExtensions(_ rawList: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for item in rawList {
            let cleaned = StringNormalization.normalizeExtension(item)
            if !cleaned.isEmpty, seen.insert(cleaned).inserted {
                result.append(cleaned)
            }
        }
        return result
    }

    public init(
        indexedFolders: [IndexedFolder] = [],
        exclusions: ExclusionRules = ExclusionRules(),
        showHiddenFiles: Bool = false,
        themeMode: ThemeMode = .system,
        hotKey: HotKeySpec = .defaultOptionSpace,
        launchAtLogin: Bool = false,
        entryKindFilter: EntryKindFilter = .all,
        rememberLastQuery: Bool = true,
        lastQuery: String = "",
        layoutMode: PanelLayoutMode = .singleColumn,
        themeAccent: ThemeAccent = .gray,
        sortMode: SearchSortMode = .relevance,
        foldersOnTop: Bool = false,
        quickExtensions: [String] = SearchConfig.defaultQuickExtensions,
        lightPanelBorderWidth: Double = SearchConfig.defaultLightPanelBorderWidth,
        darkPanelBorderWidth: Double = SearchConfig.defaultDarkPanelBorderWidth,
        lightPanelTransparency: Double = SearchConfig.defaultLightPanelTransparency,
        darkPanelTransparency: Double = SearchConfig.defaultDarkPanelTransparency
    ) {
        self.indexedFolders = indexedFolders
        self.exclusions = exclusions
        self.showHiddenFiles = showHiddenFiles
        self.themeMode = themeMode
        self.hotKey = hotKey
        self.launchAtLogin = launchAtLogin
        self.entryKindFilter = entryKindFilter
        self.rememberLastQuery = rememberLastQuery
        self.lastQuery = lastQuery
        self.layoutMode = layoutMode
        self.themeAccent = themeAccent
        self.sortMode = sortMode
        self.foldersOnTop = foldersOnTop
        self.quickExtensions = Self.normalizeQuickExtensions(quickExtensions)
        self.lightPanelBorderWidth = Self.clampPanelBorderWidth(
            lightPanelBorderWidth,
            default: Self.defaultLightPanelBorderWidth
        )
        self.darkPanelBorderWidth = Self.clampPanelBorderWidth(
            darkPanelBorderWidth,
            default: Self.defaultDarkPanelBorderWidth
        )
        self.lightPanelTransparency = Self.clampPanelTransparency(
            lightPanelTransparency,
            default: Self.defaultLightPanelTransparency
        )
        self.darkPanelTransparency = Self.clampPanelTransparency(
            darkPanelTransparency,
            default: Self.defaultDarkPanelTransparency
        )
    }

    private enum CodingKeys: String, CodingKey {
        case indexedFolders
        case exclusions
        case showHiddenFiles
        case themeMode
        case hotKey
        case launchAtLogin
        case entryKindFilter
        case rememberLastQuery
        case lastQuery
        case layoutMode
        case themeAccent
        case sortMode
        case foldersOnTop
        case quickExtensions
        case lightPanelBorderWidth
        case darkPanelBorderWidth
        case lightPanelTransparency
        case darkPanelTransparency
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case panelTransparency
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let legacyContainer = try decoder.container(keyedBy: LegacyCodingKeys.self)
        self.indexedFolders = try container.decodeIfPresent([IndexedFolder].self, forKey: .indexedFolders) ?? []
        self.exclusions = try container.decodeIfPresent(ExclusionRules.self, forKey: .exclusions) ?? ExclusionRules()
        self.showHiddenFiles = try container.decodeIfPresent(Bool.self, forKey: .showHiddenFiles) ?? false
        self.themeMode = try container.decodeIfPresent(ThemeMode.self, forKey: .themeMode) ?? .system
        self.hotKey = try container.decodeIfPresent(HotKeySpec.self, forKey: .hotKey) ?? .defaultOptionSpace
        self.launchAtLogin = try container.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        self.entryKindFilter = try container.decodeIfPresent(EntryKindFilter.self, forKey: .entryKindFilter) ?? .all
        self.rememberLastQuery = try container.decodeIfPresent(Bool.self, forKey: .rememberLastQuery) ?? true
        self.lastQuery = try container.decodeIfPresent(String.self, forKey: .lastQuery) ?? ""
        self.layoutMode = try container.decodeIfPresent(PanelLayoutMode.self, forKey: .layoutMode) ?? .singleColumn
        self.themeAccent = try container.decodeIfPresent(ThemeAccent.self, forKey: .themeAccent) ?? .gray
        self.sortMode = try container.decodeIfPresent(SearchSortMode.self, forKey: .sortMode) ?? .relevance
        self.foldersOnTop = try container.decodeIfPresent(Bool.self, forKey: .foldersOnTop) ?? false
        if let decodedQuickExtensions = try container.decodeIfPresent([String].self, forKey: .quickExtensions) {
            self.quickExtensions = Self.normalizeQuickExtensions(decodedQuickExtensions)
        } else {
            self.quickExtensions = Self.defaultQuickExtensions
        }
        if let decodedLightBorderWidth = try container.decodeIfPresent(Double.self, forKey: .lightPanelBorderWidth) {
            self.lightPanelBorderWidth = Self.clampPanelBorderWidth(
                decodedLightBorderWidth,
                default: Self.defaultLightPanelBorderWidth
            )
        } else {
            self.lightPanelBorderWidth = Self.defaultLightPanelBorderWidth
        }
        if let decodedDarkBorderWidth = try container.decodeIfPresent(Double.self, forKey: .darkPanelBorderWidth) {
            self.darkPanelBorderWidth = Self.clampPanelBorderWidth(
                decodedDarkBorderWidth,
                default: Self.defaultDarkPanelBorderWidth
            )
        } else {
            self.darkPanelBorderWidth = Self.defaultDarkPanelBorderWidth
        }
        let legacyTransparency = try legacyContainer.decodeIfPresent(Double.self, forKey: .panelTransparency)
        if let decodedLightTransparency = try container.decodeIfPresent(Double.self, forKey: .lightPanelTransparency) {
            self.lightPanelTransparency = Self.clampPanelTransparency(
                decodedLightTransparency,
                default: Self.defaultLightPanelTransparency
            )
        } else if let legacyTransparency {
            self.lightPanelTransparency = Self.clampPanelTransparency(
                legacyTransparency,
                default: Self.defaultLightPanelTransparency
            )
        } else {
            self.lightPanelTransparency = Self.defaultLightPanelTransparency
        }
        if let decodedDarkTransparency = try container.decodeIfPresent(Double.self, forKey: .darkPanelTransparency) {
            self.darkPanelTransparency = Self.clampPanelTransparency(
                decodedDarkTransparency,
                default: Self.defaultDarkPanelTransparency
            )
        } else if let legacyTransparency {
            self.darkPanelTransparency = Self.clampPanelTransparency(
                legacyTransparency,
                default: Self.defaultDarkPanelTransparency
            )
        } else {
            self.darkPanelTransparency = Self.defaultDarkPanelTransparency
        }
    }
}
