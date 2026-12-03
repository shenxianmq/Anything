import AppKit
import AnythingCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class FileIconCache {
    static let shared = FileIconCache()

    private var folderIcon: NSImage?
    private var genericFileIcon: NSImage?
    private var extensionIcons: [String: NSImage] = [:]
    private var appBundleIcons: [String: NSImage] = [:]

    func icon(for entry: FileEntry) -> NSImage {
        let isAppBundle = entry.extLower == "app" || entry.nameLower.hasSuffix(".app")
        if isAppBundle, !entry.isDataless {
            if let cached = appBundleIcons[entry.path] {
                return cached
            }
            let image = NSWorkspace.shared.icon(forFile: entry.path)
            appBundleIcons[entry.path] = image
            return image
        }

        if entry.isDirectory {
            if let folderIcon {
                return folderIcon
            }
            let image = NSWorkspace.shared.icon(for: .folder)
            folderIcon = image
            return image
        }

        let ext = entry.extLower
        if !ext.isEmpty {
            if let cached = extensionIcons[ext] {
                return cached
            }
            let image: NSImage
            if let utType = UTType(filenameExtension: ext) {
                image = NSWorkspace.shared.icon(for: utType)
            } else {
                image = cachedGenericFileIcon()
            }
            extensionIcons[ext] = image
            return image
        }

        return cachedGenericFileIcon()
    }

    private func cachedGenericFileIcon() -> NSImage {
        if let genericFileIcon {
            return genericFileIcon
        }
        let image = NSWorkspace.shared.icon(for: .data)
        genericFileIcon = image
        return image
    }

    var cachedExtensionCount: Int { extensionIcons.count }
    var cachedAppBundleCount: Int { appBundleIcons.count }
    var hasCachedFolderIcon: Bool { folderIcon != nil }
    var hasCachedGenericFileIcon: Bool { genericFileIcon != nil }

    func reset() {
        folderIcon = nil
        genericFileIcon = nil
        extensionIcons.removeAll()
        appBundleIcons.removeAll()
    }
}

@MainActor
private enum ResultRowMetadataFormatter {
    static let todayTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    static let thisYearDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd"
        return formatter
    }()

    static let otherYearDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static let byteCountFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
        return formatter
    }()

    static func formatModifiedDate(_ timestamp: TimeInterval, now: Date = Date()) -> String? {
        guard timestamp > 0 else { return nil }
        let date = Date(timeIntervalSince1970: timestamp)
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) {
            return todayTimeFormatter.string(from: date)
        }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return thisYearDateFormatter.string(from: date)
        }
        return otherYearDateFormatter.string(from: date)
    }

    static func formatFileSize(_ size: UInt64) -> String {
        let clamped = Int64(min(size, UInt64(Int64.max)))
        return byteCountFormatter.string(fromByteCount: clamped)
    }
}

public struct ResultRowView: View {
    private static let homeDirectoryPath = FileManager.default.homeDirectoryForCurrentUser.path

    public let result: SearchResult
    public let isSelected: Bool
    public let sortMode: SearchSortMode

    @State private var isHovered = false

    public init(result: SearchResult, isSelected: Bool, sortMode: SearchSortMode = .relevance) {
        self.result = result
        self.isSelected = isSelected
        self.sortMode = sortMode
    }

    public var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: fileIcon(for: result.entry))
                .resizable()
                .interpolation(.high)
                .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(result.entry.name)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(AnythingTheme.panelPrimaryTextColor)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let badge = matchBadge(for: result) {
                        Text(badge)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(AnythingTheme.accentColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule()
                                    .fill(AnythingTheme.selectionFillColor)
                            )
                    }

                    if result.entry.isDataless {
                        Text("云端")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(AnythingTheme.panelSecondaryTextColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule()
                                    .fill(AnythingTheme.panelControlSurfaceColor)
                            )
                    }

                    Spacer(minLength: 4)

                    if let metadataText = sortMetadataText(for: result.entry) {
                        Text(metadataText)
                            .font(.system(size: 10.5, weight: .regular))
                            .monospacedDigit()
                            .foregroundStyle(AnythingTheme.panelSecondaryTextColor)
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    if !result.entry.isDirectory && !result.entry.extLower.isEmpty {
                        Text(result.entry.extLower.uppercased())
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(AnythingTheme.panelSecondaryTextColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(AnythingTheme.panelControlSurfaceColor)
                            )
                    }
                }

                Text(parentDisplayPath(for: result.entry.path))
                    .font(.system(size: 11))
                    .foregroundStyle(AnythingTheme.panelSecondaryTextColor)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let snippetText = formattedSnippet(for: result) {
                    Text(snippetText)
                        .font(.system(size: 11))
                        .foregroundStyle(AnythingTheme.panelSecondaryTextColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: AnythingTheme.rowCornerRadius, style: .continuous)
                .fill(backgroundFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AnythingTheme.rowCornerRadius, style: .continuous)
                .strokeBorder(selectedBorderColor, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
    }

    private var selectedBorderColor: Color {
        guard isSelected, AnythingTheme.state.accent != .gray else {
            return Color.clear
        }
        return AnythingTheme.accentColor.opacity(0.18)
    }

    private var backgroundFill: Color {
        if isSelected {
            return AnythingTheme.panelSelectedRowFillColor
        }
        if isHovered {
            return AnythingTheme.panelRowHoverFillColor
        }
        return Color.clear
    }

    private func fileIcon(for entry: FileEntry) -> NSImage {
        FileIconCache.shared.icon(for: entry)
    }

    private func parentDisplayPath(for fullPath: String) -> String {
        let parent = URL(fileURLWithPath: fullPath).deletingLastPathComponent().path
        let home = Self.homeDirectoryPath
        if parent.hasPrefix(home) {
            return "~" + parent.dropFirst(home.count)
        }
        return parent
    }

    private func sortMetadataText(for entry: FileEntry) -> String? {
        switch sortMode {
        case .relevance:
            return nil
        case .modifiedDate:
            return ResultRowMetadataFormatter.formatModifiedDate(entry.modifiedAt)
        case .fileSize:
            guard !entry.isDirectory else { return nil }
            return ResultRowMetadataFormatter.formatFileSize(entry.size)
        }
    }

    private func matchBadge(for result: SearchResult) -> String? {
        switch result.matchKind {
        case .pinyinInitials, .pinyinFull:
            return "拼音"
        case .contentMatch:
            return "内容"
        case .extensionOnly:
            return "扩展名"
        case .exactName, .prefixName, .substringName, .pathMatch:
            return nil
        }
    }

    private func formattedSnippet(for result: SearchResult) -> String? {
        if let snippet = result.contentSnippet {
            if let page = snippet.pageNumber {
                return "第 \(page) 页 · \(snippet.snippet)"
            }
            if let line = snippet.lineNumber {
                return "第 \(line) 行 · \(snippet.snippet)"
            }
            return snippet.snippet
        }
        return result.matchedSnippet
    }
}
