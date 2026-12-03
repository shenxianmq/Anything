import AppKit
import Carbon.HIToolbox

public enum PanelKeyCommand: Equatable, Sendable {
    case moveUp
    case moveDown
    case submit
    case reveal
    case copyPath
    case quickLook
    case escape
    case selectAll
    case undo
    case redo
    case cut
    case copy
    case paste

    public enum Context: Sendable {
        case panelNavigation
        case searchFieldEditing(allowSpaceQuickLook: Bool, hasTextSelection: Bool)
        case quickLook
    }

    public static func effectiveModifiers(of event: NSEvent) -> NSEvent.ModifierFlags {
        event.modifierFlags.intersection([.command, .option, .control, .shift])
    }

    public static func parse(_ event: NSEvent, context: Context) -> PanelKeyCommand? {
        guard event.type == .keyDown else { return nil }
        let flags = effectiveModifiers(of: event)
        let keyCode = Int(event.keyCode)

        switch context {
        case .panelNavigation:
            if flags == [.command], keyCode == kVK_ANSI_Y {
                return .quickLook
            }
            if keyCode == kVK_Escape {
                return .escape
            }
            if flags.isEmpty, keyCode == kVK_Space {
                return .quickLook
            }
            if keyCode == kVK_UpArrow {
                return .moveUp
            }
            if keyCode == kVK_DownArrow {
                return .moveDown
            }
            if keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter {
                if flags == [.command] {
                    return .reveal
                }
                if flags.isEmpty {
                    return .submit
                }
            }
            if flags == [.command], keyCode == kVK_ANSI_C {
                return .copyPath
            }
            return nil

        case .searchFieldEditing(let allowSpaceQuickLook, let hasTextSelection):
            if allowSpaceQuickLook, flags.isEmpty, keyCode == kVK_Space {
                return .quickLook
            }
            if flags == [.command] {
                switch keyCode {
                case kVK_ANSI_A:
                    return .selectAll
                case kVK_ANSI_Z:
                    return .undo
                case kVK_ANSI_X:
                    return .cut
                case kVK_ANSI_C:
                    return hasTextSelection ? .copy : .copyPath
                case kVK_ANSI_V:
                    return .paste
                case kVK_ANSI_Y:
                    return .quickLook
                case kVK_Return, kVK_ANSI_KeypadEnter:
                    return .reveal
                default:
                    return nil
                }
            }
            if flags == [.command, .shift], keyCode == kVK_ANSI_Z {
                return .redo
            }
            return nil

        case .quickLook:
            switch keyCode {
            case kVK_UpArrow:
                return .moveUp
            case kVK_DownArrow:
                return .moveDown
            case kVK_Space, kVK_Escape:
                return .quickLook
            case kVK_ANSI_Y where flags == [.command]:
                return .quickLook
            case kVK_Return, kVK_ANSI_KeypadEnter:
                return flags == [.command] ? .reveal : .submit
            case kVK_ANSI_C where flags == [.command]:
                return .copyPath
            default:
                return nil
            }
        }
    }

    public static func isDeleteKey(_ event: NSEvent) -> Bool {
        let keyCode = Int(event.keyCode)
        return keyCode == kVK_Delete || keyCode == kVK_ForwardDelete
    }

    public static func isCommandY(_ event: NSEvent) -> Bool {
        event.type == .keyDown
            && effectiveModifiers(of: event) == [.command]
            && Int(event.keyCode) == kVK_ANSI_Y
    }

    public static func isCommandReturn(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let keyCode = Int(event.keyCode)
        return (keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter)
            && effectiveModifiers(of: event) == [.command]
    }

    public static func isEscapeKey(_ event: NSEvent) -> Bool {
        event.type == .keyDown && Int(event.keyCode) == kVK_Escape
    }
}
