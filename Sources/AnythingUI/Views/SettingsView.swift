import AppKit
import AnythingCore
import SwiftUI

public struct SettingsView: View {
    @Bindable private var viewModel: SettingsViewModel

    @State private var selectedTab: SettingsTab
    @State private var folderInput: String = ""
    @State private var excludedFolderInput: String = ""
    @State private var excludedFilenameInput: String = ""
    @State private var excludedKeywordInput: String = ""
    @State private var quickExtensionInput: String = ""
    @State private var isRecordingHotKey: Bool = false

    @FocusState private var focusedField: SettingsField?

    private enum SettingsTab: String, CaseIterable, Identifiable {
        case general
        case appearance
        case folders
        case exclusions

        var id: String { rawValue }

        var title: String {
            switch self {
            case .general:
                return "常规"
            case .appearance:
                return "外观"
            case .folders:
                return "索引目录"
            case .exclusions:
                return "排除规则"
            }
        }

        var systemImage: String {
            switch self {
            case .general:
                return "gearshape"
            case .appearance:
                return "paintbrush"
            case .folders:
                return "folder"
            case .exclusions:
                return "line.3.horizontal.decrease.circle"
            }
        }
    }

    private enum SettingsField: Hashable {
        case folderPath
        case excludedFolder
        case excludedFilename
        case excludedKeyword
        case quickExtension
    }

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
        _selectedTab = State(initialValue: viewModel.config.indexedFolders.isEmpty ? .folders : .general)
    }

    public var body: some View {
        VStack(spacing: 0) {
            tabNavigationBar
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 12)

            Rectangle()
                .fill(AnythingTheme.dividerColor)
                .frame(height: 1)

            if let errorMessage = viewModel.lastErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(AnythingTheme.dangerColor)
                    Text(errorMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(AnythingTheme.dangerColor)
                    Spacer()
                    if viewModel.showOpenLoginItemsAction {
                        Button("打开登录项设置") {
                            viewModel.openLoginItemsSettings()
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(AnythingTheme.accentColor)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(AnythingTheme.dangerColor.opacity(0.08))
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch selectedTab {
                    case .general:
                        generalSection
                    case .appearance:
                        appearanceSection
                    case .folders:
                        foldersSection
                    case .exclusions:
                        exclusionsSection
                    }
                }
                .padding(18)
            }
        }
        .frame(width: 580, height: 540)
        .background(AnythingTheme.canvasColor)
        .onAppear {
            viewModel.syncLaunchAtLoginStatus()
        }
    }

    private var tabNavigationBar: some View {
        HStack(spacing: 4) {
            ForEach(SettingsTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
                    selectedTab = tab
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: tab.systemImage)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        Text(tab.title)
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(isSelected ? AnythingTheme.primaryTextColor : AnythingTheme.secondaryTextColor)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? AnythingTheme.selectionFillColor(for: .gray) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                isSelected ? AnythingTheme.borderColor : Color.clear,
                                lineWidth: 1
                            )
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AnythingTheme.subtleSurfaceColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(AnythingTheme.borderColor, lineWidth: 1)
        )
    }

    // MARK: - 常规

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("系统与快捷键")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AnythingTheme.primaryTextColor)

                    HStack {
                        Toggle(
                            "登录时自动启动",
                            isOn: Binding(
                                get: { viewModel.config.launchAtLogin },
                                set: { viewModel.setLaunchAtLogin($0) }
                            )
                        )
                        if viewModel.launchAtLoginRequiresApproval {
                            Spacer()
                            Button("需在系统设置中允许") {
                                viewModel.openLoginItemsSettings()
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled()
                            .font(.system(size: 11.5))
                            .foregroundStyle(AnythingTheme.accentColor)
                        }
                    }

                    Divider()

                    HStack {
                        Text("全局呼出快捷键")
                            .font(.system(size: 13))
                            .foregroundStyle(AnythingTheme.primaryTextColor)
                        Spacer()
                        HotKeyRecorderControl(
                            spec: viewModel.config.hotKey,
                            isRecording: $isRecordingHotKey
                        ) { newSpec in
                            viewModel.setHotKey(newSpec)
                        }
                        Button("恢复默认") {
                            viewModel.setHotKey(.defaultOptionSpace)
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .font(.system(size: 11.5))
                        .foregroundStyle(AnythingTheme.accentColor)
                    }
                }
            }

            settingsCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("搜索行为")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AnythingTheme.primaryTextColor)

                    VStack(alignment: .leading, spacing: 3) {
                        Toggle(
                            "再次唤起时记住上次搜索（默认全选文本）",
                            isOn: Binding(
                                get: { viewModel.config.rememberLastQuery },
                                set: { viewModel.setRememberLastQuery($0) }
                            )
                        )
                        Text("关闭后每次重新唤起搜索面板将自动清空输入。")
                            .font(.system(size: 11))
                            .foregroundStyle(AnythingTheme.secondaryTextColor)
                            .padding(.leading, 22)
                    }

                    Divider()

                    Toggle(
                        "默认显示隐藏文件",
                        isOn: Binding(
                            get: { viewModel.config.showHiddenFiles },
                            set: { viewModel.setShowHiddenFiles($0) }
                        )
                    )
                }
            }

            settingsCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("快捷筛选后缀")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(AnythingTheme.primaryTextColor)
                        Spacer()
                        Button("恢复默认") {
                            viewModel.resetQuickExtensionsToDefault()
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .font(.system(size: 11.5))
                        .foregroundStyle(AnythingTheme.accentColor)
                        .disabled(viewModel.config.quickExtensions == SearchConfig.defaultQuickExtensions)
                        .opacity(viewModel.config.quickExtensions == SearchConfig.defaultQuickExtensions ? 0.45 : 1.0)
                    }

                    Text("自定义搜索栏显示的快捷后缀，支持逗号或空格分隔批量添加（例如 ts, py, yml）。")
                        .font(.system(size: 11))
                        .foregroundStyle(AnythingTheme.secondaryTextColor)

                    HStack(spacing: 8) {
                        TextField("输入后缀，如 ts, py（回车添加）", text: $quickExtensionInput)
                            .textFieldStyle(.plain)
                            .focusEffectDisabled()
                            .focused($focusedField, equals: .quickExtension)
                            .font(.system(size: 12))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(AnythingTheme.canvasColor)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(
                                        focusedField == .quickExtension ? AnythingTheme.focusBorderColor : AnythingTheme.borderColor,
                                        lineWidth: AnythingTheme.inputFocusBorderWidth
                                    )
                            )
                            .onSubmit {
                                addQuickExtensionFromInput()
                            }

                        Button("添加") {
                            addQuickExtensionFromInput()
                        }
                        .disabled(quickExtensionInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if viewModel.config.quickExtensions.isEmpty {
                        Text("暂无快捷后缀，可在上方添加或在搜索栏临时输入。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(AnythingTheme.secondaryTextColor)
                    } else {
                        FlowTagsView(
                            items: viewModel.config.quickExtensions,
                            prefix: ".",
                            monospaced: true
                        ) { ext in
                            viewModel.removeQuickExtension(ext)
                        }
                    }
                }
            }

            settingsCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("关于与版本")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AnythingTheme.primaryTextColor)

                    HStack(spacing: 8) {
                        Text("Anything")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(AnythingTheme.primaryTextColor)

                        Text("v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0")")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(AnythingTheme.accentColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule()
                                    .fill(AnythingTheme.selectionFillColor)
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(AnythingTheme.accentColor.opacity(0.32), lineWidth: 1)
                            )

                        Spacer()

                        Button {
                            if let url = URL(string: "https://github.com/shenxianmq/Anything") {
                                NSWorkspace.shared.open(url)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.up.right.square")
                                    .font(.system(size: 11, weight: .medium))
                                Text("GitHub 仓库")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(AnythingTheme.accentColor)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(AnythingTheme.subtleSurfaceColor)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(AnythingTheme.borderColor, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                    }

                    Text("纯本地极速文件与内容搜索工具，零 Spotlight 依赖，支持拼音首字母、路径浏览与文件内容检索")
                        .font(.system(size: 12))
                        .foregroundStyle(AnythingTheme.secondaryTextColor)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("作者：shenxianmq · 开源仓库：github.com/shenxianmq/Anything")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(AnythingTheme.secondaryTextColor)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - 外观

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("布局与主题")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AnythingTheme.primaryTextColor)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("面板布局")
                                .font(.system(size: 13))
                                .foregroundStyle(AnythingTheme.primaryTextColor)
                            Spacer()
                            Picker(
                                "",
                                selection: Binding(
                                    get: { viewModel.config.layoutMode },
                                    set: { viewModel.setLayoutMode($0) }
                                )
                            ) {
                                ForEach(PanelLayoutMode.allCases, id: \.self) { mode in
                                    Text(mode.displayTitle).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 180)
                        }
                        Text("双栏模式在右侧实时展示文件缩略图与属性详情。")
                            .font(.system(size: 11))
                            .foregroundStyle(AnythingTheme.secondaryTextColor)
                    }

                    Divider()

                    HStack {
                        Text("外观主题")
                            .font(.system(size: 13))
                            .foregroundStyle(AnythingTheme.primaryTextColor)
                        Spacer()
                        Picker(
                            "",
                            selection: Binding(
                                get: { viewModel.config.themeMode },
                                set: { viewModel.setThemeMode($0) }
                            )
                        ) {
                            Text("跟随系统").tag(ThemeMode.system)
                            Text("浅色").tag(ThemeMode.light)
                            Text("深色").tag(ThemeMode.dark)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 220)
                    }

                    Divider()

                    HStack {
                        Text("主题色")
                            .font(.system(size: 13))
                            .foregroundStyle(AnythingTheme.primaryTextColor)
                        Spacer()
                        HStack(spacing: 8) {
                            ForEach(ThemeAccent.allCases, id: \.self) { accent in
                                let isSelected = viewModel.config.themeAccent == accent
                                let swatchColor = AnythingTheme.accentColor(for: accent)
                                Button {
                                    viewModel.setThemeAccent(accent)
                                } label: {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(swatchColor)
                                            .frame(width: 10, height: 10)
                                        Text(accent.displayTitle)
                                            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                            .foregroundStyle(isSelected ? swatchColor : AnythingTheme.primaryTextColor)
                                    }
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 5)
                                    .background(
                                        Capsule()
                                            .fill(isSelected ? AnythingTheme.selectionFillColor(for: accent) : AnythingTheme.subtleSurfaceColor)
                                    )
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(
                                                isSelected ? swatchColor.opacity(0.65) : AnythingTheme.borderColor,
                                                lineWidth: 1
                                            )
                                    )
                                }
                                .buttonStyle(.plain)
                                .focusEffectDisabled()
                            }
                        }
                    }
                }
            }

            settingsCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("面板质感")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(AnythingTheme.primaryTextColor)
                        Spacer()
                        Button("恢复默认") {
                            viewModel.resetPanelAppearanceToDefault()
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .font(.system(size: 11.5))
                        .foregroundStyle(AnythingTheme.accentColor)
                        .disabled(viewModel.isDefaultPanelAppearance)
                        .opacity(viewModel.isDefaultPanelAppearance ? 0.45 : 1.0)
                    }

                    panelModeSurfaceGroup(
                        title: "白天模式",
                        systemImage: "sun.max.fill",
                        borderWidth: Binding(
                            get: { viewModel.config.lightPanelBorderWidth },
                            set: { viewModel.setLightPanelBorderWidth($0) }
                        ),
                        transparency: Binding(
                            get: { viewModel.config.lightPanelTransparency },
                            set: { viewModel.setLightPanelTransparency($0) }
                        )
                    )

                    panelModeSurfaceGroup(
                        title: "黑夜模式",
                        systemImage: "moon.fill",
                        borderWidth: Binding(
                            get: { viewModel.config.darkPanelBorderWidth },
                            set: { viewModel.setDarkPanelBorderWidth($0) }
                        ),
                        transparency: Binding(
                            get: { viewModel.config.darkPanelTransparency },
                            set: { viewModel.setDarkPanelTransparency($0) }
                        )
                    )

                    Text("白天与黑夜外观独立生效；数值越高磨砂越通透，边框设为 0.0 pt 可关闭外描边。")
                        .font(.system(size: 11))
                        .foregroundStyle(AnythingTheme.secondaryTextColor)
                }
            }
        }
    }

    private func panelModeSurfaceGroup(
        title: String,
        systemImage: String,
        borderWidth: Binding<Double>,
        transparency: Binding<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(AnythingTheme.accentColor)
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AnythingTheme.primaryTextColor)
            }

            HStack(spacing: 12) {
                Text("边框粗细")
                    .font(.system(size: 12.5))
                    .foregroundStyle(AnythingTheme.primaryTextColor)
                    .frame(width: 72, alignment: .leading)

                Slider(
                    value: borderWidth,
                    in: SearchConfig.panelBorderWidthRange,
                    step: 0.1
                )
                .tint(AnythingTheme.accentColor)

                Text(String(format: "%.1f pt", borderWidth.wrappedValue))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(AnythingTheme.secondaryTextColor)
                    .frame(width: 46, alignment: .trailing)
            }

            HStack(spacing: 12) {
                Text("面板透明度")
                    .font(.system(size: 12.5))
                    .foregroundStyle(AnythingTheme.primaryTextColor)
                    .frame(width: 72, alignment: .leading)

                Slider(
                    value: transparency,
                    in: SearchConfig.panelTransparencyRange,
                    step: 0.02
                )
                .tint(AnythingTheme.accentColor)

                Text("\(Int((transparency.wrappedValue * 100).rounded()))%")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(AnythingTheme.secondaryTextColor)
                    .frame(width: 46, alignment: .trailing)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AnythingTheme.canvasColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(AnythingTheme.borderColor, lineWidth: 1)
        )
    }

    // MARK: - 索引目录

    private var foldersSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自定义索引目录")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AnythingTheme.primaryTextColor)
                    Text("仅索引您主动添加的目录（100% 独立于 Spotlight）。支持本地与 ~/Library/CloudStorage 目录。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(AnythingTheme.secondaryTextColor)
                }
                Spacer()
                Text("已索引 \(viewModel.indexedEntryCount) 项")
                    .font(.system(size: 11.5))
                    .foregroundStyle(AnythingTheme.secondaryTextColor)
            }

            HStack(spacing: 8) {
                Button("选择目录...") {
                    pickFolderWithPanel()
                }
                .buttonStyle(.borderedProminent)
                .tint(AnythingTheme.accentColor)

                let cloudFolders = viewModel.discoverCloudStorageFolders()
                if !cloudFolders.isEmpty {
                    Menu("添加 CloudStorage") {
                        ForEach(cloudFolders, id: \.path) { url in
                            Button(url.lastPathComponent) {
                                Task { await viewModel.addFolder(url: url) }
                            }
                        }
                    }
                }

                Spacer()

                Button {
                    Task { await viewModel.rebuildIndexNow() }
                } label: {
                    HStack(spacing: 5) {
                        if viewModel.isRebuilding {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.7)
                        }
                        Text(viewModel.isRebuilding ? "正在重建..." : "重建索引")
                    }
                }
                .disabled(viewModel.isRebuilding)
            }

            HStack(spacing: 8) {
                TextField("手动输入目录路径（支持 ~/Library/CloudStorage/...）", text: $folderInput)
                    .textFieldStyle(.plain)
                    .focusEffectDisabled()
                    .focused($focusedField, equals: .folderPath)
                    .font(.system(size: 12))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(AnythingTheme.cardColor)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                focusedField == .folderPath ? AnythingTheme.focusBorderColor : AnythingTheme.borderColor,
                                lineWidth: AnythingTheme.inputFocusBorderWidth
                            )
                    )
                    .onSubmit {
                        addFolderFromInput()
                    }

                Button("添加") {
                    addFolderFromInput()
                }
                .disabled(folderInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            VStack(spacing: 6) {
                if viewModel.config.indexedFolders.isEmpty {
                    Text("当前无索引目录，请在上方选择或输入目录路径。")
                        .font(.system(size: 12))
                        .foregroundStyle(AnythingTheme.secondaryTextColor)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 28)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(AnythingTheme.cardColor)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(AnythingTheme.borderColor, lineWidth: 1)
                        )
                } else {
                    ForEach(viewModel.config.indexedFolders) { folder in
                        HStack(spacing: 10) {
                            Image(systemName: "folder.fill")
                                .foregroundStyle(AnythingTheme.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(folder.displayName)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(AnythingTheme.primaryTextColor)
                                Text(folder.path)
                                    .font(.system(size: 11))
                                    .foregroundStyle(AnythingTheme.secondaryTextColor)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Button {
                                Task { await viewModel.removeFolder(id: folder.id) }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 12))
                                    .foregroundStyle(AnythingTheme.dangerColor)
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled()
                            .help("移除此索引目录")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(AnythingTheme.cardColor)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(AnythingTheme.borderColor, lineWidth: 1)
                        )
                    }
                }
            }
        }
    }

    // MARK: - 排除规则

    private var exclusionsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            exclusionGroup(
                title: "排除文件夹",
                subtitle: "匹配目录名或路径片段时，跳过该子树索引（例如 node_modules、.git）。",
                placeholder: "输入目录名，回车添加",
                text: $excludedFolderInput,
                field: .excludedFolder,
                items: viewModel.config.exclusions.excludedFolders,
                onAdd: { value in
                    Task { await viewModel.addExcludedFolder(value) }
                },
                onRemove: { value in
                    Task { await viewModel.removeExcludedFolder(value) }
                }
            ) {
                let allAdded = viewModel.hasAllRecommendedBuildExclusions
                Button(allAdded ? "已添加常见构建目录" : "一键添加常见构建目录") {
                    Task { await viewModel.addRecommendedBuildExclusions() }
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .font(.system(size: 11.5))
                .foregroundStyle(allAdded ? AnythingTheme.secondaryTextColor : AnythingTheme.accentColor)
                .disabled(allAdded)
                .opacity(allAdded ? 0.65 : 1.0)
            }

            exclusionGroup(
                title: "排除文件名",
                subtitle: "精确文件名或通配模式（例如 .DS_Store、*.tmp）。",
                placeholder: "输入文件名或通配符，回车添加",
                text: $excludedFilenameInput,
                field: .excludedFilename,
                items: viewModel.config.exclusions.excludedFilenames,
                onAdd: { value in
                    Task { await viewModel.addExcludedFilename(value) }
                },
                onRemove: { value in
                    Task { await viewModel.removeExcludedFilename(value) }
                }
            )

            exclusionGroup(
                title: "排除关键词",
                subtitle: "名称或路径包含以下关键词时从索引和结果中排除。",
                placeholder: "输入排除关键词，回车添加",
                text: $excludedKeywordInput,
                field: .excludedKeyword,
                items: viewModel.config.exclusions.excludedKeywords,
                onAdd: { value in
                    Task { await viewModel.addExcludedKeyword(value) }
                },
                onRemove: { value in
                    Task { await viewModel.removeExcludedKeyword(value) }
                }
            )
        }
    }

    private func exclusionGroup<HeaderAction: View>(
        title: String,
        subtitle: String,
        placeholder: String,
        text: Binding<String>,
        field: SettingsField,
        items: [String],
        onAdd: @escaping (String) -> Void,
        onRemove: @escaping (String) -> Void,
        @ViewBuilder headerAction: () -> HeaderAction = { EmptyView() }
    ) -> some View {
        settingsCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AnythingTheme.primaryTextColor)
                    Spacer()
                    headerAction()
                }
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(AnythingTheme.secondaryTextColor)

                HStack(spacing: 8) {
                    TextField(placeholder, text: text)
                        .textFieldStyle(.plain)
                        .focusEffectDisabled()
                        .focused($focusedField, equals: field)
                        .font(.system(size: 12))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(AnythingTheme.canvasColor)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(
                                    focusedField == field ? AnythingTheme.focusBorderColor : AnythingTheme.borderColor,
                                    lineWidth: AnythingTheme.inputFocusBorderWidth
                                )
                        )
                        .onSubmit {
                            let trimmed = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            onAdd(trimmed)
                            text.wrappedValue = ""
                        }

                    Button("添加") {
                        let trimmed = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        onAdd(trimmed)
                        text.wrappedValue = ""
                    }
                    .disabled(text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if !items.isEmpty {
                    FlowTagsView(items: items, onRemove: onRemove)
                }
            }
        }
    }

    private func settingsCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(AnythingTheme.cardColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(AnythingTheme.borderColor, lineWidth: 1)
            )
    }

    private func addQuickExtensionFromInput() {
        let trimmed = quickExtensionInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        viewModel.addQuickExtension(trimmed)
        quickExtensionInput = ""
    }

    private func addFolderFromInput() {
        let raw = folderInput
        folderInput = ""
        Task { await viewModel.addFolder(path: raw) }
    }

    private func pickFolderWithPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = "添加到索引"

        if panel.runModal() == .OK, let url = panel.url {
            Task { await viewModel.addFolder(url: url) }
        }
    }
}

private struct FlowTagsView: View {
    let items: [String]
    var prefix: String = ""
    var monospaced: Bool = false
    let onRemove: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items, id: \.self) { item in
                    HStack(spacing: 4) {
                        Text("\(prefix)\(item)")
                            .font(.system(size: 11.5, design: monospaced ? .monospaced : .default))
                            .foregroundStyle(AnythingTheme.primaryTextColor)
                        Button {
                            onRemove(item)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(AnythingTheme.secondaryTextColor)
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill(AnythingTheme.subtleSurfaceColor)
                    )
                }
            }
        }
    }
}

private struct HotKeyRecorderControl: View {
    let spec: HotKeySpec
    @Binding var isRecording: Bool
    let onRecorded: (HotKeySpec) -> Void

    @State private var monitor: Any?

    var body: some View {
        Button {
            if isRecording {
                stopRecording()
            } else {
                startRecording()
            }
        } label: {
            Text(isRecording ? "请按下组合键..." : CarbonHotKeyManager.displayString(for: spec))
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(isRecording ? AnythingTheme.accentColor : AnythingTheme.primaryTextColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(AnythingTheme.subtleSurfaceColor)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            isRecording ? AnythingTheme.focusBorderColor : AnythingTheme.borderColor,
                            lineWidth: AnythingTheme.inputFocusBorderWidth
                        )
                )
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onDisappear {
            stopRecording()
        }
    }

    private func startRecording() {
        stopRecording()
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if PanelKeyCommand.isEscapeKey(event) {
                stopRecording()
                return nil
            }
            let carbonMods = CarbonHotKeyManager.carbonModifiers(from: event.modifierFlags)
            guard carbonMods != 0 else {
                return nil
            }
            let newSpec = HotKeySpec(keyCode: UInt32(event.keyCode), modifiers: carbonMods)
            stopRecording()
            onRecorded(newSpec)
            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
