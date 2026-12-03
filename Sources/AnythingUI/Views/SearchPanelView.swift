import AppKit
import AnythingCore
import SwiftUI

@MainActor
@Observable
final class PanelPresentationState {
    var isPinned: Bool = false
    var layoutMode: PanelLayoutMode = .singleColumn
}

public struct SearchPanelView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable private var viewModel: SearchViewModel
    private let presentationState: PanelPresentationState
    private let onSearchFieldReady: ((RestrainedNSTextField) -> Void)?
    private let onTogglePin: () -> Void
    private let onToggleLayoutMode: () -> Void
    private let onToggleQuickLook: () -> Void
    private let onSelectRow: () -> Void
    private let onEscape: () -> Void
    private let onOpenSettings: () -> Void

    @State private var isSearchFocused: Bool = false
    @State private var customExtInput: String = ""
    @State private var isAddingCustomExt: Bool = false
    @State private var isAddExtHovered: Bool = false
    @State private var isSortMenuHovered: Bool = false
    @State private var lastTappedResultID: String?
    @State private var lastTappedAt: TimeInterval = 0
    @State private var copyFeedback = CopyPathFeedback()
    @FocusState private var isExtFieldFocused: Bool

    private var filterActiveTextColor: Color {
        AnythingTheme.state.accent == .gray ? AnythingTheme.panelPrimaryTextColor : AnythingTheme.accentColor
    }

    init(
        viewModel: SearchViewModel,
        presentationState: PanelPresentationState,
        onSearchFieldReady: ((RestrainedNSTextField) -> Void)? = nil,
        onTogglePin: @escaping () -> Void,
        onToggleLayoutMode: @escaping () -> Void = {},
        onToggleQuickLook: @escaping () -> Void,
        onSelectRow: @escaping () -> Void = {},
        onEscape: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.presentationState = presentationState
        self.onSearchFieldReady = onSearchFieldReady
        self.onTogglePin = onTogglePin
        self.onToggleLayoutMode = onToggleLayoutMode
        self.onToggleQuickLook = onToggleQuickLook
        self.onSelectRow = onSelectRow
        self.onEscape = onEscape
        self.onOpenSettings = onOpenSettings
    }

    public init(
        viewModel: SearchViewModel,
        onOpenSettings: @escaping () -> Void = {}
    ) {
        self.viewModel = viewModel
        let state = PanelPresentationState()
        state.layoutMode = viewModel.layoutMode
        self.presentationState = state
        self.onSearchFieldReady = nil
        self.onTogglePin = {}
        self.onToggleLayoutMode = {}
        self.onToggleQuickLook = {}
        self.onSelectRow = {}
        self.onEscape = {}
        self.onOpenSettings = onOpenSettings
    }

    public var body: some View {
        let panelShape = RoundedRectangle(cornerRadius: AnythingTheme.panelCornerRadius, style: .continuous)
        VStack(spacing: 0) {
            searchHeader
            dividerLine
            extensionFilterStrip
            dividerLine
            resultsArea
            dividerLine
            footerBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .background(panelShape.fill(AnythingTheme.activePanelGlassTintColor))
        .clipShape(panelShape)
        .overlay {
            let borderWidth = AnythingTheme.activePanelBorderWidth(isDark: colorScheme == .dark)
            if borderWidth > 0 {
                panelShape
                    .strokeBorder(AnythingTheme.panelGlassBorderColor, lineWidth: borderWidth)
                    .allowsHitTesting(false)
            }
        }
    }

    private var searchHeader: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(AnythingTheme.panelSecondaryTextColor)

                RestrainedSearchField(
                    text: $viewModel.queryText,
                    isFocused: $isSearchFocused,
                    onFieldReady: onSearchFieldReady,
                    hasSelectedResult: { viewModel.selectedResult != nil },
                    onMoveUp: { viewModel.moveSelectionUp() },
                    onMoveDown: { viewModel.moveSelectionDown() },
                    onSubmit: { viewModel.openSelected() },
                    onReveal: { viewModel.revealSelectedInFinder() },
                    onCopyPath: { viewModel.copySelectedPath() },
                    onQuickLook: onToggleQuickLook,
                    onEscape: onEscape,
                    onTabComplete: { viewModel.completeSelectedPath() }
                )
                .frame(height: 24)
                .focusEffectDisabled()

                if !viewModel.queryText.isEmpty {
                    Button {
                        viewModel.queryText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(AnythingTheme.panelSecondaryTextColor)
                    }
                    .buttonStyle(.plain)
                    .help("清空搜索")
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: AnythingTheme.inputCornerRadius, style: .continuous)
                    .fill(AnythingTheme.panelInputFillColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AnythingTheme.inputCornerRadius, style: .continuous)
                    .strokeBorder(
                        AnythingTheme.panelDividerColor,
                        lineWidth: AnythingTheme.inputFocusBorderWidth
                    )
            )
            .focusEffectDisabled()

            HStack(spacing: 6) {
                headerToggleButton(
                    systemName: "doc.text.magnifyingglass",
                    isActive: viewModel.searchContent,
                    help: "搜文件内容（纯文本/代码/MD/JSON/PDF）"
                ) {
                    viewModel.searchContent.toggle()
                }

                headerToggleButton(
                    systemName: viewModel.includeHidden ? "eye.fill" : "eye.slash",
                    isActive: viewModel.includeHidden,
                    help: "显示隐藏文件"
                ) {
                    viewModel.includeHidden.toggle()
                }

                headerToggleButton(
                    systemName: presentationState.layoutMode == .dualColumn ? "sidebar.right" : "rectangle.split.2x1",
                    isActive: false,
                    help: presentationState.layoutMode == .dualColumn ? "切换为单栏视图" : "切换为双栏预览视图"
                ) {
                    onToggleLayoutMode()
                }

                headerToggleButton(
                    systemName: presentationState.isPinned ? "pin.fill" : "pin",
                    isActive: presentationState.isPinned,
                    help: presentationState.isPinned ? "取消固定窗口" : "固定窗口"
                ) {
                    onTogglePin()
                }

                Button(action: onOpenSettings) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(AnythingTheme.panelSecondaryTextColor)
                        .frame(width: 30, height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(AnythingTheme.panelControlSurfaceColor)
                        )
                }
                .buttonStyle(.plain)
                .help("偏好设置")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var extensionFilterStrip: some View {
        HStack(spacing: 12) {
            kindFilterSegmentedControl
                .layoutPriority(1)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(viewModel.quickExtensions, id: \.self) { ext in
                        let isActive = viewModel.extensionFilters.contains { $0.lowercased() == ext }
                        ExtensionFilterChip(
                            label: ".\(ext)",
                            isActive: isActive,
                            activeColor: filterActiveTextColor
                        ) {
                            viewModel.toggleExtensionFilter(ext)
                        }
                    }

                    ForEach(viewModel.extensionFilters.filter { !viewModel.quickExtensions.contains($0.lowercased()) }, id: \.self) { customExt in
                        HStack(spacing: 4) {
                            Text(".\(customExt)")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            Button {
                                viewModel.removeExtensionFilter(customExt)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                            }
                            .buttonStyle(.plain)
                        }
                        .foregroundStyle(filterActiveTextColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            Capsule()
                                .fill(AnythingTheme.panelRowHoverFillColor)
                        )
                    }

                    if isAddingCustomExt {
                        TextField("ext", text: $customExtInput)
                            .textFieldStyle(.plain)
                            .focusEffectDisabled()
                            .focused($isExtFieldFocused)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(AnythingTheme.panelPrimaryTextColor)
                            .frame(width: 52)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(AnythingTheme.panelInputFillColor)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(
                                        isExtFieldFocused ? AnythingTheme.focusBorderColor : AnythingTheme.panelDividerColor,
                                        lineWidth: AnythingTheme.inputFocusBorderWidth
                                    )
                            )
                            .onSubmit {
                                commitCustomExtInput()
                            }
                            .onExitCommand {
                                cancelCustomExtInput()
                            }
                            .onChange(of: isExtFieldFocused) { _, focused in
                                if !focused && customExtInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    isAddingCustomExt = false
                                }
                            }
                    } else {
                        Button {
                            isAddingCustomExt = true
                            isExtFieldFocused = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(isAddExtHovered ? AnythingTheme.panelPrimaryTextColor : AnythingTheme.panelSecondaryTextColor)
                                .frame(width: 22, height: 22)
                                .background(
                                    Circle()
                                        .fill(isAddExtHovered ? AnythingTheme.panelRowHoverFillColor : Color.clear)
                                )
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            isAddExtHovered = hovering
                        }
                        .help("添加临时后缀筛选")
                        .accessibilityLabel("添加临时后缀筛选")
                    }
                }
                .padding(.vertical, 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                if viewModel.isSearching {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.7)
                }

                if viewModel.results.isEmpty && viewModel.indexedFolderCount == 0 && !viewModel.isPathBrowseMode {
                    Button("添加目录") {
                        onOpenSettings()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AnythingTheme.accentColor)
                    .fixedSize(horizontal: true, vertical: false)
                }

                sortModeMenu
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func commitCustomExtInput() {
        let trimmed = customExtInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            viewModel.addExtensionFilter(trimmed)
        }
        customExtInput = ""
        isExtFieldFocused = false
        isAddingCustomExt = false
    }

    private func cancelCustomExtInput() {
        customExtInput = ""
        isExtFieldFocused = false
        isAddingCustomExt = false
    }

    private var sortModeMenu: some View {
        let foregroundColor: Color = isSortMenuHovered
            ? AnythingTheme.panelPrimaryTextColor
            : AnythingTheme.panelSecondaryTextColor
        return Menu {
            ForEach(SearchSortMode.allCases, id: \.self) { mode in
                Button {
                    viewModel.sortMode = mode
                } label: {
                    if viewModel.sortMode == mode {
                        Label(mode.displayTitle, systemImage: "checkmark")
                    } else {
                        Text(mode.displayTitle)
                    }
                }
            }

            Divider()

            Button {
                viewModel.foldersOnTop.toggle()
            } label: {
                if viewModel.foldersOnTop {
                    Label("文件夹置顶", systemImage: "checkmark")
                } else {
                    Text("文件夹置顶")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 10, weight: .medium))
                Text(viewModel.sortMode.displayTitle)
                    .font(.system(size: 11, weight: .medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .opacity(0.65)
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(isSortMenuHovered ? AnythingTheme.panelRowHoverFillColor : Color.clear)
            )
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .focusEffectDisabled()
        .onHover { hovering in
            isSortMenuHovered = hovering
        }
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
        .help("排序方式：\(viewModel.sortMode.displayTitle)\(viewModel.foldersOnTop ? "（文件夹置顶）" : "")")
        .accessibilityLabel("排序方式：\(viewModel.sortMode.displayTitle)")
    }

    private var kindFilterSegmentedControl: some View {
        HStack(spacing: 2) {
            ForEach(EntryKindFilter.allCases, id: \.self) { kind in
                let isSelected = viewModel.kindFilter == kind
                Button {
                    viewModel.kindFilter = kind
                } label: {
                    Text(kind.displayTitle)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? filterActiveTextColor : AnythingTheme.panelSecondaryTextColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .contentShape(Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("筛选：\(kind.displayTitle)")
            }
        }
        .padding(2)
        .background(
            Capsule()
                .fill(AnythingTheme.panelControlSurfaceColor)
        )
    }

    @ViewBuilder
    private var resultsArea: some View {
        if viewModel.indexedFolderCount == 0 && !viewModel.isPathBrowseMode && viewModel.results.isEmpty {
            emptyStateView(
                icon: "folder.badge.plus",
                title: "尚未添加索引目录",
                subtitle: "首次启动默认空索引范围。请在设置中添加本地目录或 CloudStorage 目录。",
                actionTitle: "打开设置添加目录",
                action: onOpenSettings
            )
        } else if viewModel.queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && viewModel.extensionFilters.isEmpty {
            emptyStateView(
                icon: "magnifyingglass",
                title: "输入关键字或拼音首字母搜索",
                subtitle: "支持文件名、路径、拼音首字母、扩展名过滤，以及开启内容直扫。",
                actionTitle: nil,
                action: nil
            )
        } else if presentationState.layoutMode == .dualColumn {
            HStack(spacing: 0) {
                resultsContentView
                    .frame(width: 440)
                    .frame(maxHeight: .infinity)

                Rectangle()
                    .fill(AnythingTheme.panelDividerColor)
                    .frame(width: 1)

                ResultDetailPreviewView(result: viewModel.selectedResult)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            resultsContentView
        }
    }

    @ViewBuilder
    private var resultsContentView: some View {
        if viewModel.results.isEmpty && !viewModel.isSearching {
            if viewModel.isPathBrowseMode {
                if !viewModel.pathBrowseDirectoryExists {
                    emptyStateView(
                        icon: "folder.badge.questionmark",
                        title: "未找到该路径",
                        subtitle: "支持以 / 开头的绝对路径或以 ~/ 开头的家目录路径。",
                        actionTitle: nil,
                        action: nil
                    )
                } else {
                    emptyStateView(
                        icon: "folder",
                        title: "目录为空或无匹配项",
                        subtitle: "可尝试调整筛选条件、关键词，或开启显示隐藏文件。",
                        actionTitle: nil,
                        action: nil
                    )
                }
            } else {
                emptyStateView(
                    icon: viewModel.kindFilter == .folders ? "folder.badge.questionmark" : "doc.questionmark",
                    title: viewModel.kindFilter == .folders ? "未找到匹配文件夹" : "未找到匹配文件",
                    subtitle: "请尝试调整关键字、类型筛选、扩展名过滤或显示隐藏文件选项。",
                    actionTitle: nil,
                    action: nil
                )
            }
        } else {
            resultsListView
        }
    }

    private var resultsListView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(viewModel.results.enumerated()), id: \.element.id) { index, result in
                        ResultRowView(
                            result: result,
                            isSelected: index == viewModel.selectedIndex,
                            sortMode: viewModel.sortMode
                        )
                        .id(result.id)
                        .onTapGesture {
                            handleRowTap(index: index, resultID: result.id)
                        }
                        .contextMenu {
                            Button("打开") {
                                viewModel.selectResult(at: index)
                                viewModel.openSelected()
                            }
                            Button("在 Finder 中显示") {
                                viewModel.selectResult(at: index)
                                viewModel.revealSelectedInFinder()
                            }
                            Button("复制完整路径") {
                                viewModel.selectResult(at: index)
                                viewModel.copySelectedPath()
                            }
                            Divider()
                            Button("快速预览") {
                                viewModel.selectResult(at: index)
                                onToggleQuickLook()
                            }
                            Button("显示简介") {
                                viewModel.selectResult(at: index)
                                viewModel.showInfoForSelected()
                            }
                            Button("隔空投送") {
                                viewModel.selectResult(at: index)
                                viewModel.airDropSelected()
                            }
                            Divider()
                            Button("移到废纸篓", role: .destructive) {
                                viewModel.selectResult(at: index)
                                viewModel.trashSelected()
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .onChange(of: viewModel.selectedIndex) { _, newIndex in
                if viewModel.results.indices.contains(newIndex) {
                    proxy.scrollTo(viewModel.results[newIndex].id)
                }
            }
        }
    }

    private func handleRowTap(index: Int, resultID: String) {
        isExtFieldFocused = false
        if customExtInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            isAddingCustomExt = false
        }
        isSearchFocused = false
        viewModel.selectResult(at: index)
        onSelectRow()

        let now = ProcessInfo.processInfo.systemUptime
        if lastTappedResultID == resultID, (now - lastTappedAt) <= NSEvent.doubleClickInterval {
            lastTappedResultID = nil
            lastTappedAt = 0
            viewModel.openSelected()
        } else {
            lastTappedResultID = resultID
            lastTappedAt = now
        }
    }

    private func emptyStateView(
        icon: String,
        title: String,
        subtitle: String,
        actionTitle: String?,
        action: (() -> Void)?
    ) -> some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(AnythingTheme.panelSecondaryTextColor)
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(AnythingTheme.panelPrimaryTextColor)
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(AnythingTheme.panelSecondaryTextColor)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .tint(AnythingTheme.accentColor)
                    .controlSize(.small)
                    .padding(.top, 4)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 24)
    }

    private var footerBar: some View {
        let hasSelection = viewModel.selectedResult != nil
        return HStack(spacing: 2) {
            FooterActionButton(
                systemName: "arrow.up.forward.app",
                label: "打开",
                helpText: "打开 (↵)",
                isEnabled: hasSelection
            ) {
                viewModel.openSelected()
            }

            FooterActionButton(
                systemName: "folder",
                label: "在访达中显示",
                helpText: "在访达中显示 (⌘↵)",
                isEnabled: hasSelection
            ) {
                viewModel.revealSelectedInFinder()
            }

            FooterActionButton(
                systemName: "eye",
                label: "快速预览",
                helpText: "快速预览 (Space / ⌘Y)",
                isEnabled: hasSelection
            ) {
                onToggleQuickLook()
            }

            FooterActionButton(
                systemName: copyFeedback.didCopy ? "checkmark.circle.fill" : "doc.on.doc",
                label: copyFeedback.didCopy ? "已复制" : "复制路径",
                helpText: "复制路径 (⌘C)",
                isHighlighted: copyFeedback.didCopy,
                isEnabled: hasSelection
            ) {
                handleCopyPathAction()
            }

            FooterActionButton(
                systemName: "dot.radiowaves.left.and.right",
                label: "隔空投送",
                helpText: "通过隔空投送共享",
                isEnabled: hasSelection
            ) {
                viewModel.airDropSelected()
            }

            FooterActionButton(
                systemName: "trash",
                label: "移到废纸篓",
                helpText: "移到废纸篓",
                isEnabled: hasSelection
            ) {
                viewModel.trashSelected()
            }

            FooterActionButton(
                systemName: "info.circle",
                label: "显示简介",
                helpText: "在访达中显示简介",
                isEnabled: hasSelection
            ) {
                viewModel.showInfoForSelected()
            }

            FooterActionButton(
                systemName: presentationState.isPinned ? "eraser" : "xmark.circle",
                label: presentationState.isPinned ? "清空" : "关闭",
                helpText: presentationState.isPinned ? "清空 (Esc)" : "关闭 (Esc)",
                isEnabled: true
            ) {
                onEscape()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            UnevenRoundedRectangle(
                topLeadingRadius: 0,
                bottomLeadingRadius: AnythingTheme.panelCornerRadius,
                bottomTrailingRadius: AnythingTheme.panelCornerRadius,
                topTrailingRadius: 0,
                style: .continuous
            )
            .fill(AnythingTheme.panelFooterBackdropColor)
        )
        .onDisappear {
            copyFeedback.reset()
        }
    }

    private func handleCopyPathAction() {
        guard viewModel.selectedResult != nil else { return }
        viewModel.copySelectedPath()
        copyFeedback.trigger()
    }

    private func headerToggleButton(
        systemName: String,
        isActive: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isActive ? AnythingTheme.accentColor : AnythingTheme.panelSecondaryTextColor)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isActive ? AnythingTheme.selectionFillColor : AnythingTheme.panelControlSurfaceColor)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            isActive ? AnythingTheme.accentColor.opacity(0.4) : Color.clear,
                            lineWidth: 1
                        )
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var dividerLine: some View {
        Rectangle()
            .fill(AnythingTheme.panelDividerColor)
            .frame(height: 1)
    }
}

private struct ExtensionFilterChip: View {
    let label: String
    let isActive: Bool
    let activeColor: Color
    let action: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: isActive ? .semibold : .medium, design: .monospaced))
                .foregroundStyle(
                    isActive
                        ? activeColor
                        : (isHovered ? AnythingTheme.panelPrimaryTextColor : AnythingTheme.panelSecondaryTextColor)
                )
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill(isHovered ? AnythingTheme.panelRowHoverFillColor : Color.clear)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct FooterActionButton: View {
    let systemName: String
    let label: String
    let helpText: String
    var isHighlighted: Bool = false
    let isEnabled: Bool
    let action: () -> Void

    @State private var isHovered: Bool = false

    private var iconColor: Color {
        if isHighlighted {
            return AnythingTheme.accentColor
        }
        return isHovered ? AnythingTheme.panelPrimaryTextColor : AnythingTheme.panelSecondaryTextColor
    }

    private var labelColor: Color {
        if isHighlighted {
            return AnythingTheme.accentColor
        }
        return isHovered ? AnythingTheme.panelPrimaryTextColor : AnythingTheme.panelSecondaryTextColor
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: systemName)
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(iconColor)
                    .frame(width: 28, height: 24)

                Text(label)
                    .font(.system(size: 11, weight: (isHighlighted || isHovered) ? .medium : .regular))
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity, minHeight: 54, maxHeight: 54)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        isHighlighted
                            ? AnythingTheme.selectionFillColor
                            : (isHovered && isEnabled ? AnythingTheme.panelRowHoverFillColor : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isHighlighted
                            ? AnythingTheme.accentColor.opacity(0.35)
                            : (isHovered && isEnabled ? AnythingTheme.panelDividerColor : Color.clear),
                        lineWidth: 0.75
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1.0 : 0.38)
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .onHover { hovering in
            isHovered = hovering
        }
        .help(helpText)
    }
}
