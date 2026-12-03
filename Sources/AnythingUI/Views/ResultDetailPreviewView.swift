import AppKit
import AnythingCore
import Foundation
import QuickLookThumbnailing
import SwiftUI

private struct FilePreviewMetadata: Sendable {
    let fileSize: Int64?
    let typeDescription: String?
    let creationDate: Date?
    let modificationDate: Date?
    let lastOpenedDate: Date?
}

public struct ResultDetailPreviewView: View {
    public let result: SearchResult?

    @State private var thumbnailImage: NSImage?
    @State private var metadata: FilePreviewMetadata?
    @State private var copyFeedback = CopyPathFeedback()

    @MainActor
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy/MM/dd HH:mm"
        return formatter
    }()

    public init(result: SearchResult?) {
        self.result = result
    }

    public var body: some View {
        Group {
            if let result {
                detailContent(for: result)
            } else {
                emptyPlaceholder
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AnythingTheme.panelPreviewBackdropColor)
        .task(id: result?.entry.path) {
            await loadPreviewAndMetadata(for: result)
        }
        .onDisappear {
            copyFeedback.reset()
        }
    }

    private func detailContent(for result: SearchResult) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(spacing: 14) {
                previewCard(for: result)

                VStack(spacing: 4) {
                    Text(result.entry.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AnythingTheme.panelPrimaryTextColor)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .truncationMode(.middle)

                    Text(subtitleText(for: result))
                        .font(.system(size: 11.5))
                        .foregroundStyle(AnythingTheme.panelSecondaryTextColor)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)

                Rectangle()
                    .fill(AnythingTheme.panelDividerColor)
                    .frame(height: 1)

                metadataSection(for: result)

                if let snippet = result.contentSnippet {
                    Rectangle()
                        .fill(AnythingTheme.panelDividerColor)
                        .frame(height: 1)

                    snippetCard(for: snippet)
                }
            }
            .padding(16)
        }
    }

    private func previewCard(for result: SearchResult) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AnythingTheme.panelGlassCardColor)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(AnythingTheme.panelDividerColor, lineWidth: 1)
                )

            if let thumbnailImage {
                Image(nsImage: thumbnailImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: Color.black.opacity(0.12), radius: 6, y: 2)
                    .padding(14)
            } else {
                VStack(spacing: 8) {
                    Image(nsImage: FileIconCache.shared.icon(for: result.entry))
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 76, height: 76)

                    if result.entry.isDataless {
                        HStack(spacing: 4) {
                            Image(systemName: "icloud")
                                .font(.system(size: 10.5, weight: .medium))
                            Text("云端文件")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(AnythingTheme.accentColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(
                            Capsule()
                                .fill(AnythingTheme.selectionFillColor)
                        )
                    }
                }
                .padding(14)
            }
        }
        .frame(height: 158)
        .frame(maxWidth: .infinity)
    }

    private func metadataSection(for result: SearchResult) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                Text("路径")
                    .font(.system(size: 11.5))
                    .foregroundStyle(AnythingTheme.panelSecondaryTextColor)
                    .frame(width: 74, alignment: .leading)

                Text(result.entry.path)
                    .font(.system(size: 11.5))
                    .foregroundStyle(AnythingTheme.panelPrimaryTextColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contextMenu {
                        Button("复制完整路径") {
                            copyFeedback.copy(result.entry.path)
                        }
                    }

                Button {
                    copyFeedback.copy(result.entry.path)
                } label: {
                    Image(systemName: copyFeedback.didCopy ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(copyFeedback.didCopy ? AnythingTheme.accentColor : AnythingTheme.panelSecondaryTextColor)
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(copyFeedback.didCopy ? AnythingTheme.selectionFillColor : AnythingTheme.panelControlSurfaceColor)
                        )
                }
                .buttonStyle(.plain)
                .help(copyFeedback.didCopy ? "已复制路径" : "复制完整路径")
            }

            metadataRow(label: "创建时间", value: formattedDate(metadata?.creationDate))
            metadataRow(label: "最后修改时间", value: formattedDate(effectiveModificationDate(for: result)))
            metadataRow(label: "上次打开时间", value: formattedDate(metadata?.lastOpenedDate))
        }
    }

    private func metadataRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(AnythingTheme.panelSecondaryTextColor)
                .frame(width: 74, alignment: .leading)

            Text(value)
                .font(.system(size: 11.5))
                .foregroundStyle(AnythingTheme.panelPrimaryTextColor)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func snippetCard(for snippet: ContentMatchSnippet) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "text.quote")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(AnythingTheme.accentColor)

                Text(snippetHeader(for: snippet))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AnythingTheme.accentColor)
            }

            Text(snippet.snippet)
                .font(.system(size: 11.5))
                .foregroundStyle(AnythingTheme.panelPrimaryTextColor)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(AnythingTheme.panelGlassCardColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(AnythingTheme.panelDividerColor, lineWidth: 1)
        )
    }

    private var emptyPlaceholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "sidebar.right")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(AnythingTheme.panelSecondaryTextColor.opacity(0.8))
            Text("选择一项查看文件详情")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(AnythingTheme.panelSecondaryTextColor)
        }
        .padding(24)
    }

    private func subtitleText(for result: SearchResult) -> String {
        if result.entry.isDirectory {
            return "文件夹"
        }

        let typeLabel: String
        if let localizedType = metadata?.typeDescription, !localizedType.isEmpty {
            typeLabel = localizedType
        } else if !result.entry.extLower.isEmpty {
            typeLabel = "\(result.entry.extLower.uppercased()) 文件"
        } else {
            typeLabel = "文件"
        }

        let fallbackSize: Int64? = result.entry.size > 0 ? Int64(clamping: result.entry.size) : nil
        let sizeBytes = metadata?.fileSize ?? fallbackSize
        if let sizeBytes {
            let formattedSize = ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
            return "\(typeLabel) · \(formattedSize)"
        }
        return typeLabel
    }

    private func effectiveModificationDate(for result: SearchResult) -> Date? {
        if let modDate = metadata?.modificationDate {
            return modDate
        }
        if result.entry.modifiedAt > 0 {
            return Date(timeIntervalSince1970: result.entry.modifiedAt)
        }
        return nil
    }

    private func formattedDate(_ date: Date?) -> String {
        guard let date else { return "—" }
        return Self.dateFormatter.string(from: date)
    }

    private func snippetHeader(for snippet: ContentMatchSnippet) -> String {
        if let page = snippet.pageNumber {
            return "匹配片段 · 第 \(page) 页"
        }
        if let line = snippet.lineNumber {
            return "匹配片段 · 第 \(line) 行"
        }
        return "匹配片段"
    }

    @MainActor
    private func loadPreviewAndMetadata(for result: SearchResult?) async {
        thumbnailImage = nil
        copyFeedback.reset()
        guard let result else {
            metadata = nil
            return
        }

        let entry = result.entry
        let url = URL(fileURLWithPath: entry.path)

        let keys: Set<URLResourceKey> = [
            .creationDateKey,
            .contentModificationDateKey,
            .contentAccessDateKey,
            .fileSizeKey,
            .localizedTypeDescriptionKey
        ]
        if let values = try? url.resourceValues(forKeys: keys) {
            metadata = FilePreviewMetadata(
                fileSize: values.fileSize.map(Int64.init),
                typeDescription: values.localizedTypeDescription,
                creationDate: values.creationDate,
                modificationDate: values.contentModificationDate,
                lastOpenedDate: values.contentAccessDate
            )
        } else {
            metadata = FilePreviewMetadata(
                fileSize: entry.size > 0 ? Int64(clamping: entry.size) : nil,
                typeDescription: nil,
                creationDate: nil,
                modificationDate: entry.modifiedAt > 0 ? Date(timeIntervalSince1970: entry.modifiedAt) : nil,
                lastOpenedDate: nil
            )
        }

        // 云端占位文件或文件夹不请求缩略图，避免触发云端下载
        guard !entry.isDataless, !entry.isDirectory else {
            return
        }
        guard FileManager.default.fileExists(atPath: entry.path) else {
            return
        }

        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: 280, height: 200),
            scale: scale,
            representationTypes: .thumbnail
        )

        do {
            let representation = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            guard !Task.isCancelled else { return }
            thumbnailImage = representation.nsImage
        } catch {
            guard !Task.isCancelled else { return }
            thumbnailImage = nil
        }
    }
}
