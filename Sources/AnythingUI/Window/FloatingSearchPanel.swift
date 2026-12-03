import AppKit
import QuickLookUI

public final class FloatingSearchPanel: NSPanel {
    public weak var quickLookHost: SearchPanelController?

    public var onEscapeKey: (() -> Bool)?
    public var onQuickLookShortcut: (() -> Bool)?
    public var onMoveUp: (() -> Void)?
    public var onMoveDown: (() -> Void)?
    public var onSubmit: (() -> Void)?
    public var onReveal: (() -> Void)?
    public var onCopyPath: (() -> Void)?
    public var onRefocusSearchInput: ((NSEvent) -> Bool)?

    public init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public override nonisolated func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated {
            quickLookHost?.acceptsPreviewPanelControl(panel) ?? false
        }
    }

    public override nonisolated func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            quickLookHost?.beginPreviewPanelControl(panel)
        }
    }

    public override nonisolated func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            quickLookHost?.endPreviewPanelControl(panel)
        }
    }

    public override func cancelOperation(_ sender: Any?) {
        if onEscapeKey?() == true {
            return
        }
        super.cancelOperation(sender)
    }

    public override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown,
           let searchField = activeSearchTextField(),
           searchField.handleSpaceKeyDownIfNeeded(event) {
            return
        }
        if PanelKeyCommand.isCommandReturn(event),
           (firstResponder as? NSTextView)?.hasMarkedText() != true {
            onReveal?()
            return
        }
        super.sendEvent(event)
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleNavigationOrShortcutEvent(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        if handleNavigationOrShortcutEvent(event) {
            return
        }
        if !(firstResponder is NSTextView),
           shouldRefocusSearchField(for: event),
           onRefocusSearchInput?(event) == true {
            return
        }
        super.keyDown(with: event)
    }

    private func activeSearchTextField() -> RestrainedNSTextField? {
        if let field = firstResponder as? RestrainedNSTextField {
            return field
        }
        if let editor = firstResponder as? NSTextView,
           let delegate = editor.delegate,
           let field = (delegate as AnyObject) as? RestrainedNSTextField {
            return field
        }
        return nil
    }

    private func shouldRefocusSearchField(for event: NSEvent) -> Bool {
        let flags = PanelKeyCommand.effectiveModifiers(of: event)
        guard flags.intersection([.command, .control]).isEmpty else {
            return false
        }
        if PanelKeyCommand.isDeleteKey(event) {
            return true
        }
        guard let chars = event.characters, !chars.isEmpty else {
            return false
        }
        return chars.unicodeScalars.contains { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F && !(0xF700...0xF8FF).contains(scalar.value)
        }
    }

    private func handleNavigationOrShortcutEvent(_ event: NSEvent) -> Bool {
        let textEditor = firstResponder as? NSTextView
        let isEditingText = textEditor != nil
        let hasMarkedText = textEditor?.hasMarkedText() ?? false

        if PanelKeyCommand.isCommandY(event) {
            return onQuickLookShortcut?() ?? false
        }

        if hasMarkedText {
            return false
        }

        if PanelKeyCommand.isCommandReturn(event) {
            onReveal?()
            return true
        }

        if PanelKeyCommand.isEscapeKey(event) {
            return onEscapeKey?() ?? false
        }

        guard !isEditingText,
              let command = PanelKeyCommand.parse(event, context: .panelNavigation) else {
            return false
        }

        switch command {
        case .quickLook:
            return onQuickLookShortcut?() ?? false
        case .escape:
            return onEscapeKey?() ?? false
        case .moveUp:
            onMoveUp?()
            return true
        case .moveDown:
            onMoveDown?()
            return true
        case .submit:
            onSubmit?()
            return true
        case .reveal:
            onReveal?()
            return true
        case .copyPath:
            onCopyPath?()
            return true
        case .selectAll, .undo, .redo, .cut, .copy, .paste:
            return false
        }
    }
}
