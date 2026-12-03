import AppKit
import SwiftUI

@MainActor
public final class RestrainedFieldEditor: NSTextView {
    public static func makeFieldEditor() -> RestrainedFieldEditor {
        let editor = RestrainedFieldEditor(usingTextLayoutManager: false)
        editor.isFieldEditor = true
        editor.focusRingType = .none
        editor.insertionPointColor = NSColor.textColor
        return editor
    }

    public override var focusRingType: NSFocusRingType {
        get { .none }
        set {}
    }

    public override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        super.drawInsertionPoint(in: rect, color: color, turnedOn: flag)
    }
}

public final class RestrainedNSTextField: NSTextField {
    public var onQuickLook: (() -> Void)?
    public var onReveal: (() -> Void)?
    public var onCopyPath: (() -> Void)?
    public var hasSelectedResult: (() -> Bool)?
    public var didNavigateResults: Bool = false

    public override var focusRingType: NSFocusRingType {
        get { .none }
        set {}
    }

    public override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            didNavigateResults = false
            if let editor = currentEditor() as? NSTextView {
                editor.focusRingType = .none
                editor.insertionPointColor = NSColor.textColor
            }
        }
        return became
    }

    public func shouldInterceptSpaceForQuickLook(event: NSEvent) -> Bool {
        let flags = PanelKeyCommand.effectiveModifiers(of: event)
        guard flags.isEmpty,
              PanelKeyCommand.parse(
                  event,
                  context: .searchFieldEditing(allowSpaceQuickLook: true, hasTextSelection: false)
              ) == .quickLook else {
            return false
        }
        guard didNavigateResults else {
            return false
        }
        guard hasSelectedResult?() ?? false else {
            return false
        }
        if let editor = currentEditor() as? NSTextView, editor.hasMarkedText() {
            return false
        }
        return true
    }

    @discardableResult
    public func handleSpaceKeyDownIfNeeded(_ event: NSEvent) -> Bool {
        guard shouldInterceptSpaceForQuickLook(event: event) else {
            return false
        }
        onQuickLook?()
        return true
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self || window?.firstResponder === currentEditor() else {
            return super.performKeyEquivalent(with: event)
        }

        if handleSpaceKeyDownIfNeeded(event) {
            return true
        }

        let editor = currentEditor() as? NSTextView
        let hasTextSelection = (editor?.selectedRange().length ?? 0) > 0
        guard let command = PanelKeyCommand.parse(
            event,
            context: .searchFieldEditing(allowSpaceQuickLook: false, hasTextSelection: hasTextSelection)
        ) else {
            return super.performKeyEquivalent(with: event)
        }

        switch command {
        case .selectAll:
            if let editor {
                editor.selectAll(nil)
                return true
            }
        case .undo:
            if let editor {
                editor.undoManager?.undo()
                return true
            }
        case .redo:
            if let editor {
                editor.undoManager?.redo()
                return true
            }
        case .cut:
            if let editor {
                editor.cut(nil)
                return true
            }
        case .copy:
            if let editor {
                editor.copy(nil)
                return true
            }
        case .copyPath:
            onCopyPath?()
            return true
        case .paste:
            if let editor {
                editor.paste(nil)
                return true
            }
        case .quickLook:
            onQuickLook?()
            return true
        case .reveal:
            onReveal?()
            return true
        case .moveUp, .moveDown, .submit, .escape:
            break
        }
        return super.performKeyEquivalent(with: event)
    }
}

public struct RestrainedSearchField: NSViewRepresentable {
    @Binding private var text: String
    @Binding private var isFocused: Bool
    private let placeholder: String
    private let onFieldReady: ((RestrainedNSTextField) -> Void)?
    private let hasSelectedResult: () -> Bool
    private let onMoveUp: () -> Void
    private let onMoveDown: () -> Void
    private let onSubmit: () -> Void
    private let onReveal: () -> Void
    private let onCopyPath: () -> Void
    private let onQuickLook: () -> Void
    private let onEscape: () -> Void
    private let onTabComplete: (() -> Bool)?

    public init(
        text: Binding<String>,
        isFocused: Binding<Bool>,
        placeholder: String = "搜索文件名、拼音首字母、路径（如 ~/.config）或 ext:swift…",
        onFieldReady: ((RestrainedNSTextField) -> Void)? = nil,
        hasSelectedResult: @escaping () -> Bool = { false },
        onMoveUp: @escaping () -> Void = {},
        onMoveDown: @escaping () -> Void = {},
        onSubmit: @escaping () -> Void = {},
        onReveal: @escaping () -> Void = {},
        onCopyPath: @escaping () -> Void = {},
        onQuickLook: @escaping () -> Void = {},
        onEscape: @escaping () -> Void = {},
        onTabComplete: (() -> Bool)? = nil
    ) {
        self._text = text
        self._isFocused = isFocused
        self.placeholder = placeholder
        self.onFieldReady = onFieldReady
        self.hasSelectedResult = hasSelectedResult
        self.onMoveUp = onMoveUp
        self.onMoveDown = onMoveDown
        self.onSubmit = onSubmit
        self.onReveal = onReveal
        self.onCopyPath = onCopyPath
        self.onQuickLook = onQuickLook
        self.onEscape = onEscape
        self.onTabComplete = onTabComplete
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    public func makeNSView(context: Context) -> RestrainedNSTextField {
        let field = RestrainedNSTextField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.font = NSFont.systemFont(ofSize: 15, weight: .regular)
        field.textColor = AnythingTheme.panelPrimaryTextNSColor
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: AnythingTheme.panelSecondaryTextNSColor,
                .font: NSFont.systemFont(ofSize: 15, weight: .regular)
            ]
        )
        field.stringValue = text
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.hasSelectedResult = hasSelectedResult
        field.onQuickLook = onQuickLook
        field.onReveal = onReveal
        field.onCopyPath = onCopyPath
        onFieldReady?(field)
        return field
    }

    public func updateNSView(_ nsView: RestrainedNSTextField, context: Context) {
        context.coordinator.parent = self
        nsView.textColor = AnythingTheme.panelPrimaryTextNSColor
        nsView.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: AnythingTheme.panelSecondaryTextNSColor,
                .font: NSFont.systemFont(ofSize: 15, weight: .regular)
            ]
        )
        nsView.hasSelectedResult = hasSelectedResult
        nsView.onQuickLook = onQuickLook
        nsView.onReveal = onReveal
        nsView.onCopyPath = onCopyPath

        if nsView.stringValue != text {
            nsView.stringValue = text
            nsView.didNavigateResults = false
            if let editor = nsView.currentEditor() as? NSTextView {
                editor.selectedRange = NSRange(location: text.utf16.count, length: 0)
            }
        }
    }

    @MainActor
    public final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: RestrainedSearchField

        init(_ parent: RestrainedSearchField) {
            self.parent = parent
        }

        public func controlTextDidBeginEditing(_ obj: Notification) {
            if let editor = obj.userInfo?["NSFieldEditor"] as? NSTextView {
                editor.focusRingType = .none
                editor.insertionPointColor = NSColor.textColor
            }
            parent.isFocused = true
        }

        public func controlTextDidEndEditing(_ obj: Notification) {
            parent.isFocused = false
        }

        public func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if let restrainedField = field as? RestrainedNSTextField {
                restrainedField.didNavigateResults = false
            }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        public func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            if textView.hasMarkedText() {
                return false
            }
            switch commandSelector {
            case #selector(NSResponder.moveUp(_:)):
                (control as? RestrainedNSTextField)?.didNavigateResults = true
                parent.onMoveUp()
                return true
            case #selector(NSResponder.moveDown(_:)):
                (control as? RestrainedNSTextField)?.didNavigateResults = true
                parent.onMoveDown()
                return true
            case #selector(NSResponder.insertNewline(_:)):
                let app: NSApplication? = NSApp
                if app?.currentEvent?.modifierFlags.contains(.command) == true {
                    parent.onReveal()
                } else {
                    parent.onSubmit()
                }
                return true
            case #selector(NSResponder.insertTab(_:)):
                return parent.onTabComplete?() ?? false
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onEscape()
                return true
            default:
                return false
            }
        }
    }
}
