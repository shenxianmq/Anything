import AnythingCore
import SwiftUI

public struct MenuBarPopoverView: View {
    private let indexedFolderCount: Int
    private let indexedEntryCount: Int
    private let hotKeyDisplay: String
    private let onOpenSearch: () -> Void
    private let onRebuildIndex: () -> Void
    private let onOpenSettings: () -> Void
    private let onOpenAbout: (() -> Void)?
    private let onQuit: () -> Void

    public init(
        indexedFolderCount: Int,
        indexedEntryCount: Int,
        hotKeySpec: HotKeySpec,
        onOpenSearch: @escaping () -> Void,
        onRebuildIndex: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onOpenAbout: (() -> Void)? = nil,
        onQuit: @escaping () -> Void
    ) {
        self.indexedFolderCount = indexedFolderCount
        self.indexedEntryCount = indexedEntryCount
        self.hotKeyDisplay = CarbonHotKeyManager.displayString(for: hotKeySpec)
        self.onOpenSearch = onOpenSearch
        self.onRebuildIndex = onRebuildIndex
        self.onOpenSettings = onOpenSettings
        self.onOpenAbout = onOpenAbout
        self.onQuit = onQuit
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AnythingTheme.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Anything")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(AnythingTheme.primaryTextColor)
                    Text("已索引 \(indexedEntryCount) 项 · \(indexedFolderCount) 个目录")
                        .font(.system(size: 11))
                        .foregroundStyle(AnythingTheme.secondaryTextColor)
                }
                Spacer()
            }

            Rectangle()
                .fill(AnythingTheme.dividerColor)
                .frame(height: 1)

            Button(action: onOpenSearch) {
                HStack {
                    Image(systemName: "sparkle.magnifyingglass")
                    Text("打开搜索面板")
                    Spacer()
                    Text(hotKeyDisplay)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(AnythingTheme.secondaryTextColor)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(AnythingTheme.selectionFillColor)
                )
            }
            .buttonStyle(.plain)
            .foregroundStyle(AnythingTheme.primaryTextColor)

            actionRow(icon: "arrow.clockwise", title: "重建索引", action: onRebuildIndex)
            actionRow(icon: "gearshape", title: "偏好设置...", action: onOpenSettings)
            if let onOpenAbout {
                actionRow(icon: "info.circle", title: "关于 Anything", action: onOpenAbout)
            }

            Rectangle()
                .fill(AnythingTheme.dividerColor)
                .frame(height: 1)

            actionRow(icon: "power", title: "退出 Anything", action: onQuit)
        }
        .padding(12)
        .frame(width: 260)
        .background(AnythingTheme.cardColor)
    }

    private func actionRow(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .frame(width: 14)
                Text(title)
                Spacer()
            }
            .font(.system(size: 12.5))
            .foregroundStyle(AnythingTheme.primaryTextColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
