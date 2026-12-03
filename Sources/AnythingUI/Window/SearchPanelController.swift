import AppKit
import AnythingCore
import QuickLookUI
import SwiftUI

@MainActor
public final class PanelShadowView: NSView {
    public let shadowInsets: NSEdgeInsets
    public let cornerRadius: CGFloat

    public init(
        frame frameRect: NSRect = .zero,
        shadowInsets: NSEdgeInsets = SearchPanelController.panelShadowInsets,
        cornerRadius: CGFloat = AnythingTheme.panelCornerRadius
    ) {
        self.shadowInsets = shadowInsets
        self.cornerRadius = cornerRadius
        super.init(frame: frameRect)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var isOpaque: Bool { false }
    public override var mouseDownCanMoveWindow: Bool { false }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(bounds)

        let cardRect = NSRect(
            x: shadowInsets.left,
            y: shadowInsets.bottom,
            width: bounds.width - shadowInsets.left - shadowInsets.right,
            height: bounds.height - shadowInsets.top - shadowInsets.bottom
        )
        guard cardRect.width > 0, cardRect.height > 0 else { return }

        let cardPath = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .path(in: cardRect)
            .cgPath

        let casterInset: CGFloat = 1.5
        let casterRect = cardRect.insetBy(dx: casterInset, dy: casterInset)
        guard casterRect.width > 0, casterRect.height > 0 else { return }

        let casterRadius = max(cornerRadius - casterInset, 0)
        let casterPath = RoundedRectangle(cornerRadius: casterRadius, style: .continuous)
            .path(in: casterRect)
            .cgPath

        context.saveGState()
        defer { context.restoreGState() }

        let clipPath = CGMutablePath()
        clipPath.addRect(bounds)
        clipPath.addPath(cardPath)
        context.addPath(clipPath)
        context.clip(using: .evenOdd)

        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let shadowAlpha: CGFloat = isDark ? 0.42 : 0.13
        let shadowBlur: CGFloat = isDark ? 24.0 : 22.0
        let shadowOffset = CGSize(width: 0, height: isDark ? -10.0 : -8.0)

        let shadowColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: shadowAlpha)
        let fillColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1.0)

        context.setShadow(offset: shadowOffset, blur: shadowBlur, color: shadowColor)
        context.setFillColor(fillColor)
        context.addPath(casterPath)
        context.fillPath()
    }
}

@MainActor
public final class PanelContainerView: NSView {
    public weak var cardView: NSView?
    public var onOutsideCardMouseDown: (() -> Void)?

    public override var isOpaque: Bool { false }

    public override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let cardView, !cardView.frame.contains(point) {
            onOutsideCardMouseDown?()
            return
        }
        super.mouseDown(with: event)
    }
}

@MainActor
public final class SearchPanelController: NSObject, NSWindowDelegate {
    public let viewModel: SearchViewModel
    public let panel: NSPanel
    public let quickLookController: QuickLookController
    public let shadowView: PanelShadowView
    public let visualEffectView: NSVisualEffectView

    public private(set) var isPinned: Bool = false
    public private(set) var isPanelVisible: Bool = false
    public private(set) var isQuickLookVisible: Bool = false
    public private(set) var activeHotKey: HotKeySpec?
    public private(set) var hotKeyRegistrationError: Error?

    public var onOpenSettings: (() -> Void)?

    public static let panelTopOffsetRatio: CGFloat = 0.11
    public static let panelShadowInsets = NSEdgeInsets(top: 20, left: 32, bottom: 40, right: 32)

    public static func panelSize(for layoutMode: PanelLayoutMode) -> NSSize {
        switch layoutMode {
        case .singleColumn:
            return NSSize(width: 680, height: 480)
        case .dualColumn:
            return NSSize(width: 880, height: 540)
        }
    }

    public static func windowSize(for layoutMode: PanelLayoutMode) -> NSSize {
        let cardSize = panelSize(for: layoutMode)
        return NSSize(
            width: cardSize.width + panelShadowInsets.left + panelShadowInsets.right,
            height: cardSize.height + panelShadowInsets.top + panelShadowInsets.bottom
        )
    }

    public static func windowFrame(forCardFrame cardFrame: NSRect) -> NSRect {
        NSRect(
            x: cardFrame.origin.x - panelShadowInsets.left,
            y: cardFrame.origin.y - panelShadowInsets.bottom,
            width: cardFrame.width + panelShadowInsets.left + panelShadowInsets.right,
            height: cardFrame.height + panelShadowInsets.bottom + panelShadowInsets.top
        )
    }

    public static func cardFrame(forWindowFrame windowFrame: NSRect) -> NSRect {
        NSRect(
            x: windowFrame.origin.x + panelShadowInsets.left,
            y: windowFrame.origin.y + panelShadowInsets.bottom,
            width: windowFrame.width - panelShadowInsets.left - panelShadowInsets.right,
            height: windowFrame.height - panelShadowInsets.bottom - panelShadowInsets.top
        )
    }

    public static func panelOrigin(for panelSize: NSSize, in visibleFrame: NSRect) -> NSPoint {
        let originX = visibleFrame.midX - (panelSize.width / 2.0)
        let topInset = visibleFrame.height * panelTopOffsetRatio
        let preferredY = visibleFrame.maxY - topInset - panelSize.height
        let maxOriginY = visibleFrame.maxY - panelSize.height
        let minOriginY = min(visibleFrame.minY + 24, maxOriginY)
        let clampedY = min(max(preferredY, minOriginY), maxOriginY)
        return NSPoint(x: originX.rounded(), y: clampedY.rounded())
    }

    public var layoutMode: PanelLayoutMode {
        presentationState.layoutMode
    }

    private let hotKeyManager: (any HotKeyRegistering)?
    private let presentationState = PanelPresentationState()
    private lazy var searchFieldEditor: RestrainedFieldEditor = RestrainedFieldEditor.makeFieldEditor()
    private weak var searchTextField: RestrainedNSTextField?
    private var pendingFocusSelectAll: Bool?
    nonisolated(unsafe) private var quickLookCloseObserver: NSObjectProtocol?

    public init(
        viewModel: SearchViewModel,
        hotKeyManager: (any HotKeyRegistering)? = nil
    ) {
        self.viewModel = viewModel
        self.hotKeyManager = hotKeyManager
        self.quickLookController = QuickLookController { [weak viewModel] in
            viewModel?.selectedPreviewURL
        }

        let initialCardSize = Self.panelSize(for: viewModel.layoutMode)
        let initialWindowSize = Self.windowSize(for: viewModel.layoutMode)
        let floatingPanel = FloatingSearchPanel(
            contentRect: NSRect(origin: .zero, size: initialWindowSize)
        )
        let shadowView = PanelShadowView(
            frame: NSRect(origin: .zero, size: initialWindowSize),
            shadowInsets: Self.panelShadowInsets,
            cornerRadius: AnythingTheme.panelCornerRadius
        )
        shadowView.translatesAutoresizingMaskIntoConstraints = false

        let visualEffectView = NSVisualEffectView(frame: NSRect(origin: .zero, size: initialCardSize))
        visualEffectView.translatesAutoresizingMaskIntoConstraints = false
        visualEffectView.material = .hudWindow
        visualEffectView.blendingMode = .behindWindow
        visualEffectView.state = .active
        visualEffectView.isEmphasized = false
        visualEffectView.maskImage = Self.makeRoundedMaskImage(cornerRadius: AnythingTheme.panelCornerRadius)

        self.panel = floatingPanel
        self.shadowView = shadowView
        self.visualEffectView = visualEffectView

        super.init()

        presentationState.layoutMode = viewModel.layoutMode

        floatingPanel.delegate = self
        floatingPanel.quickLookHost = self

        let rootView = SearchPanelView(
            viewModel: viewModel,
            presentationState: presentationState,
            onSearchFieldReady: { [weak self] field in
                self?.registerSearchTextField(field)
            },
            onTogglePin: { [weak self] in self?.togglePin() },
            onToggleLayoutMode: { [weak self] in self?.toggleLayoutMode() },
            onToggleQuickLook: { [weak self] in self?.toggleQuickLook() },
            onSelectRow: { [weak self] in self?.resignSearchInputFocus() },
            onEscape: { [weak self] in self?.handleEscape() },
            onOpenSettings: { [weak self] in self?.onOpenSettings?() }
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.safeAreaRegions = []
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.layer?.isOpaque = false

        visualEffectView.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.topAnchor.constraint(equalTo: visualEffectView.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: visualEffectView.bottomAnchor),
            hostingView.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor)
        ])

        let containerView = PanelContainerView(frame: NSRect(origin: .zero, size: initialWindowSize))
        containerView.cardView = visualEffectView
        containerView.onOutsideCardMouseDown = { [weak self] in
            guard let self, !self.isPinned, !self.isQuickLookVisible else { return }
            self.hidePanel()
        }
        containerView.addSubview(shadowView)
        containerView.addSubview(visualEffectView)

        let insets = Self.panelShadowInsets
        NSLayoutConstraint.activate([
            shadowView.topAnchor.constraint(equalTo: containerView.topAnchor),
            shadowView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
            shadowView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            shadowView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),

            visualEffectView.topAnchor.constraint(equalTo: containerView.topAnchor, constant: insets.top),
            visualEffectView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor, constant: -insets.bottom),
            visualEffectView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: insets.left),
            visualEffectView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor, constant: -insets.right)
        ])

        floatingPanel.contentView = containerView
        containerView.layoutSubtreeIfNeeded()

        floatingPanel.onEscapeKey = { [weak self] in
            guard let self else { return false }
            self.handleEscape()
            return true
        }
        floatingPanel.onQuickLookShortcut = { [weak self] in
            guard let self else { return false }
            self.toggleQuickLook()
            return true
        }
        floatingPanel.onMoveUp = { [weak self] in
            self?.viewModel.moveSelectionUp()
        }
        floatingPanel.onMoveDown = { [weak self] in
            self?.viewModel.moveSelectionDown()
        }
        floatingPanel.onSubmit = { [weak self] in
            self?.viewModel.openSelected()
        }
        floatingPanel.onReveal = { [weak self] in
            self?.viewModel.revealSelectedInFinder()
        }
        floatingPanel.onCopyPath = { [weak self] in
            self?.viewModel.copySelectedPath()
        }
        floatingPanel.onRefocusSearchInput = { [weak self] event in
            self?.refocusSearchInput(forwarding: event) ?? false
        }

        viewModel.onSelectionChange = { [weak self] _ in
            guard let self, self.isQuickLookVisible else { return }
            self.quickLookController.refreshPanelIfVisible()
        }

        viewModel.configStore.addObserver(owner: self) { [weak self] previous, current in
            guard let self, previous.layoutMode != current.layoutMode else { return }
            self.applyLayoutMode(current.layoutMode)
        }

        quickLookController.onKeyEvent = { [weak self] event in
            self?.handleQuickLookKeyEvent(event) ?? false
        }

        if hotKeyManager != nil {
            do {
                try applyHotKey(viewModel.initialHotKey)
            } catch {
                hotKeyRegistrationError = error
            }
        }
    }

    deinit {
        if let observer = quickLookCloseObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func applyHotKey(_ spec: HotKeySpec) throws {
        guard let hotKeyManager else { return }
        do {
            try hotKeyManager.register(spec: spec) { [weak self] in
                Task { @MainActor in
                    self?.togglePanel()
                }
            }
            activeHotKey = spec
            hotKeyRegistrationError = nil
        } catch {
            hotKeyRegistrationError = error
            throw error
        }
    }

    public func showPanel() {
        if !viewModel.rememberLastQuery, !viewModel.queryText.isEmpty {
            viewModel.queryText = ""
        }
        let shouldSelectAll = viewModel.rememberLastQuery && !viewModel.queryText.isEmpty

        if !isPinned || !isPanelVisible {
            positionPanelOnActiveScreen()
        }
        NSApp?.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        isPanelVisible = true
        focusSearchInput(selectAll: shouldSelectAll)

        let shouldPopulateRememberedResults = viewModel.rememberLastQuery
            && !viewModel.queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && viewModel.results.isEmpty
        Task {
            if shouldPopulateRememberedResults {
                await viewModel.performSearch()
            } else {
                await viewModel.refreshEntryCount()
            }
        }
    }

    public func hidePanel() {
        pendingFocusSelectAll = nil
        if viewModel.rememberLastQuery {
            viewModel.persistLastQueryIfNeeded()
        } else {
            if !viewModel.queryText.isEmpty {
                viewModel.queryText = ""
            }
            viewModel.persistLastQueryIfNeeded()
        }
        if isQuickLookVisible ||
           (QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared()?.dataSource === quickLookController) {
            dismissQuickLook(refocusPanel: false)
        }
        panel.orderOut(nil)
        isPanelVisible = false
    }

    public func togglePanel() {
        if isPanelVisible || panel.isVisible {
            hidePanel()
        } else {
            showPanel()
        }
    }

    public func togglePin() {
        isPinned.toggle()
        presentationState.isPinned = isPinned
    }

    public func toggleLayoutMode() {
        let nextMode: PanelLayoutMode = presentationState.layoutMode == .singleColumn ? .dualColumn : .singleColumn
        viewModel.layoutMode = nextMode
        applyLayoutMode(nextMode)
    }

    public func applyLayoutMode(_ mode: PanelLayoutMode) {
        presentationState.layoutMode = mode
        let targetCardSize = Self.panelSize(for: mode)
        let targetWindowSize = Self.windowSize(for: mode)
        let currentWindowFrame = panel.frame
        guard currentWindowFrame.size != targetWindowSize else { return }

        let currentCardFrame = Self.cardFrame(forWindowFrame: currentWindowFrame)
        var originX = currentCardFrame.midX - (targetCardSize.width / 2.0)
        var originY = currentCardFrame.maxY - targetCardSize.height

        let mouseLocation = NSEvent.mouseLocation
        let activeScreen = panel.screen
            ?? NSScreen.screens.first { $0.frame.contains(mouseLocation) }
            ?? NSScreen.main
        if let visibleFrame = activeScreen?.visibleFrame {
            let maxX = max(visibleFrame.minX, visibleFrame.maxX - targetCardSize.width)
            originX = min(max(originX, visibleFrame.minX), maxX)

            let minY = visibleFrame.minY + 12
            let maxY = max(minY, visibleFrame.maxY - targetCardSize.height)
            originY = min(max(originY, minY), maxY)
        }

        let newCardFrame = NSRect(
            x: originX.rounded(),
            y: originY.rounded(),
            width: targetCardSize.width,
            height: targetCardSize.height
        )
        let newWindowFrame = Self.windowFrame(forCardFrame: newCardFrame)
        panel.setFrame(newWindowFrame, display: true, animate: false)
        panel.contentView?.layoutSubtreeIfNeeded()
        shadowView.needsDisplay = true
    }

    public func resignSearchInputFocus() {
        pendingFocusSelectAll = nil
        if panel.firstResponder !== panel {
            panel.makeFirstResponder(panel)
        }
    }

    @discardableResult
    public func refocusSearchInput(forwarding event: NSEvent? = nil) -> Bool {
        focusSearchInput(selectAll: false, forwarding: event)
    }

    private func registerSearchTextField(_ field: RestrainedNSTextField) {
        searchTextField = field
        if isPanelVisible, let selectAll = pendingFocusSelectAll {
            pendingFocusSelectAll = nil
            focusSearchInput(selectAll: selectAll)
        }
    }

    @discardableResult
    private func focusSearchInput(selectAll: Bool, forwarding event: NSEvent? = nil) -> Bool {
        if searchTextField == nil {
            panel.contentView?.layoutSubtreeIfNeeded()
        }
        guard let searchField = searchTextField else {
            pendingFocusSelectAll = selectAll
            return false
        }
        pendingFocusSelectAll = nil

        if searchField.stringValue != viewModel.queryText {
            searchField.stringValue = viewModel.queryText
        }
        searchField.didNavigateResults = false
        panel.makeFirstResponder(searchField)
        if let editor = searchField.currentEditor() as? NSTextView {
            let length = searchField.stringValue.utf16.count
            if selectAll && length > 0 {
                editor.setSelectedRange(NSRange(location: 0, length: length))
            } else {
                editor.setSelectedRange(NSRange(location: length, length: 0))
            }
            if let event {
                editor.keyDown(with: event)
            }
        }
        return true
    }

    public func toggleQuickLook() {
        if isQuickLookVisible {
            dismissQuickLook(refocusPanel: true)
            return
        }

        guard viewModel.selectedPreviewURL != nil else {
            return
        }

        if !isPanelVisible {
            showPanel()
        }

        guard let qlPanel = QLPreviewPanel.shared() else { return }
        isQuickLookVisible = true
        qlPanel.hidesOnDeactivate = false
        qlPanel.dataSource = quickLookController
        qlPanel.delegate = quickLookController
        attachQuickLookCloseObserver(to: qlPanel)
        qlPanel.reloadData()
        qlPanel.makeKeyAndOrderFront(nil)
        if !qlPanel.isVisible {
            qlPanel.orderFrontRegardless()
            qlPanel.makeKey()
        }
    }

    public func handleEscape() {
        if isQuickLookVisible {
            dismissQuickLook(refocusPanel: true)
            return
        }

        if !isPinned {
            hidePanel()
        } else if !viewModel.queryText.isEmpty {
            viewModel.queryText = ""
        }
    }

    public func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        guard client is NSTextField else {
            return nil
        }
        return searchFieldEditor
    }

    public func windowDidResignKey(_ notification: Notification) {
        guard !isPinned else { return }
        if isQuickLookVisible {
            return
        }
        hidePanel()
    }

    public override nonisolated func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated {
            viewModel.selectedPreviewURL != nil
        }
    }

    public override nonisolated func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            guard let panel, panel.isVisible else { return }
            isQuickLookVisible = true
            panel.hidesOnDeactivate = false
            panel.dataSource = quickLookController
            panel.delegate = quickLookController
            attachQuickLookCloseObserver(to: panel)
            panel.reloadData()
        }
    }

    public override nonisolated func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            clearQuickLookOwnership(on: panel)
        }
    }

    private func dismissQuickLook(refocusPanel: Bool) {
        detachQuickLookCloseObserver()
        isQuickLookVisible = false

        if QLPreviewPanel.sharedPreviewPanelExists(),
           let qlPanel = QLPreviewPanel.shared() {
            if qlPanel.dataSource === quickLookController {
                qlPanel.dataSource = nil
            }
            if qlPanel.delegate === quickLookController {
                qlPanel.delegate = nil
            }
            qlPanel.orderOut(nil)
            if qlPanel.isVisible {
                qlPanel.order(.out, relativeTo: 0)
            }
            qlPanel.updateController()
            qlPanel.hidesOnDeactivate = true
        }

        if refocusPanel && isPanelVisible {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    private func attachQuickLookCloseObserver(to qlPanel: QLPreviewPanel) {
        detachQuickLookCloseObserver()
        quickLookCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: qlPanel,
            queue: nil
        ) { [weak self, weak qlPanel] _ in
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated {
                self?.clearQuickLookOwnership(on: qlPanel)
            }
        }
    }

    private func detachQuickLookCloseObserver() {
        if let observer = quickLookCloseObserver {
            NotificationCenter.default.removeObserver(observer)
            quickLookCloseObserver = nil
        }
    }

    private func clearQuickLookOwnership(on qlPanel: QLPreviewPanel?) {
        detachQuickLookCloseObserver()
        isQuickLookVisible = false
        guard let qlPanel else { return }
        if qlPanel.dataSource === quickLookController {
            qlPanel.dataSource = nil
        }
        if qlPanel.delegate === quickLookController {
            qlPanel.delegate = nil
        }
    }

    private func handleQuickLookKeyEvent(_ event: NSEvent) -> Bool {
        guard let command = PanelKeyCommand.parse(event, context: .quickLook) else {
            return false
        }

        switch command {
        case .moveUp:
            viewModel.moveSelectionUp()
            return true
        case .moveDown:
            viewModel.moveSelectionDown()
            return true
        case .quickLook, .escape:
            toggleQuickLook()
            return true
        case .submit:
            viewModel.openSelected()
            return true
        case .reveal:
            viewModel.revealSelectedInFinder()
            return true
        case .copyPath:
            viewModel.copySelectedPath()
            return true
        case .selectAll, .undo, .redo, .cut, .copy, .paste:
            return false
        }
    }

    private func positionPanelOnActiveScreen() {
        let mouseLocation = NSEvent.mouseLocation
        let activeScreen = NSScreen.screens.first { $0.frame.contains(mouseLocation) } ?? NSScreen.main
        guard let visibleFrame = activeScreen?.visibleFrame else { return }

        let cardSize = Self.panelSize(for: layoutMode)
        let cardOrigin = Self.panelOrigin(for: cardSize, in: visibleFrame)
        let windowFrame = Self.windowFrame(forCardFrame: NSRect(origin: cardOrigin, size: cardSize))
        panel.setFrame(windowFrame, display: true, animate: false)
    }

    private static func makeRoundedMaskImage(cornerRadius: CGFloat) -> NSImage {
        let capInset = ceil(cornerRadius * 1.6)
        let edge = max(capInset * 2 + 4, 8)
        let size = NSSize(width: edge, height: edge)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let path = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .path(in: rect)
                .cgPath
            context.setFillColor(NSColor.black.cgColor)
            context.addPath(path)
            context.fillPath()
            return true
        }
        image.capInsets = NSEdgeInsets(
            top: capInset,
            left: capInset,
            bottom: capInset,
            right: capInset
        )
        image.resizingMode = .stretch
        return image
    }
}
