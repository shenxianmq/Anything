import AppKit
import AnythingCore
import Carbon
import Foundation

public enum HotKeyError: Error, LocalizedError, Equatable, Sendable {
    case invalidSpec
    case eventHandlerInstallationFailed(OSStatus)
    case registrationFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .invalidSpec:
            return "快捷键必须包含至少一个修饰键（Command、Option、Control 或 Shift）。"
        case .eventHandlerInstallationFailed(let status):
            return "安装全局快捷键事件处理器失败 (OSStatus: \(status))。"
        case .registrationFailed(let status):
            return "注册全局快捷键失败，可能与其他应用冲突 (OSStatus: \(status))。"
        }
    }
}

public final class CarbonHotKeyManager: HotKeyRegistering, @unchecked Sendable {
    private static let hotKeySignature: OSType = 0x4246_484B // 'BFHK'
    private static let supportedModifiersMask: UInt32 = UInt32(cmdKey | optionKey | shiftKey | controlKey)

    private struct State {
        var hotKeyRef: EventHotKeyRef?
        var eventHandlerRef: EventHandlerRef?
        var activeHotKeyID: UInt32 = 0
        var activeSpec: HotKeySpec?
        var nextHotKeyID: UInt32 = 0
        var handler: (@Sendable () -> Void)?
    }

    private let lock = NSLock()
    private var state = State()

    internal var activeSpec: HotKeySpec? {
        lock.withLock { state.activeSpec }
    }

    public init() {}

    deinit {
        unregister()
    }

    public func register(spec: HotKeySpec, handler: @escaping @Sendable () -> Void) throws {
        let maskedModifiers = spec.modifiers & Self.supportedModifiersMask
        guard maskedModifiers != 0 else {
            throw HotKeyError.invalidSpec
        }
        let normalizedSpec = HotKeySpec(keyCode: spec.keyCode, modifiers: maskedModifiers)

        try lock.withLock {
            if state.hotKeyRef != nil, state.activeSpec == normalizedSpec {
                state.handler = handler
                return
            }

            let installedHandler: EventHandlerRef
            let didInstallNewHandler: Bool
            if let existingHandler = state.eventHandlerRef {
                installedHandler = existingHandler
                didInstallNewHandler = false
            } else {
                var newHandler: EventHandlerRef?
                var eventSpec = EventTypeSpec(
                    eventClass: OSType(kEventClassKeyboard),
                    eventKind: UInt32(kEventHotKeyPressed)
                )

                let installStatus = InstallEventHandler(
                    GetApplicationEventTarget(),
                    carbonHotKeyCallback,
                    1,
                    &eventSpec,
                    Unmanaged.passUnretained(self).toOpaque(),
                    &newHandler
                )
                guard installStatus == noErr, let newHandler else {
                    throw HotKeyError.eventHandlerInstallationFailed(installStatus)
                }
                installedHandler = newHandler
                didInstallNewHandler = true
            }

            state.nextHotKeyID += 1
            let newID = state.nextHotKeyID

            var registeredRef: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: newID)
            let registerStatus = RegisterEventHotKey(
                normalizedSpec.keyCode,
                normalizedSpec.modifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &registeredRef
            )

            guard registerStatus == noErr, let registeredRef else {
                if didInstallNewHandler {
                    RemoveEventHandler(installedHandler)
                }
                throw HotKeyError.registrationFailed(registerStatus)
            }

            let oldHotKeyRef = state.hotKeyRef
            state.hotKeyRef = registeredRef
            state.eventHandlerRef = installedHandler
            state.activeHotKeyID = newID
            state.activeSpec = normalizedSpec
            state.handler = handler

            if let oldHotKeyRef {
                UnregisterEventHotKey(oldHotKeyRef)
            }
        }
    }

    public func unregister() {
        lock.withLock {
            let hotKeyRef = state.hotKeyRef
            let eventHandlerRef = state.eventHandlerRef
            state.hotKeyRef = nil
            state.eventHandlerRef = nil
            state.activeHotKeyID = 0
            state.activeSpec = nil
            state.handler = nil

            if let hotKeyRef {
                UnregisterEventHotKey(hotKeyRef)
            }
            if let eventHandlerRef {
                RemoveEventHandler(eventHandlerRef)
            }
        }
    }

    fileprivate func handleHotKeyEvent(_ hotKeyID: EventHotKeyID) -> OSStatus {
        guard hotKeyID.signature == Self.hotKeySignature else {
            return OSStatus(eventNotHandledErr)
        }

        let matchedHandler: (@Sendable () -> Void)? = lock.withLock {
            guard state.activeHotKeyID == hotKeyID.id else {
                return nil
            }
            return state.handler
        }

        guard let matchedHandler else {
            return OSStatus(eventNotHandledErr)
        }

        matchedHandler()
        return noErr
    }

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        return mask
    }

    public static func cocoaModifiers(from carbonModifiers: UInt32) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if (carbonModifiers & UInt32(cmdKey)) != 0 { flags.insert(.command) }
        if (carbonModifiers & UInt32(optionKey)) != 0 { flags.insert(.option) }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { flags.insert(.shift) }
        if (carbonModifiers & UInt32(controlKey)) != 0 { flags.insert(.control) }
        return flags
    }

    public static func displayString(for spec: HotKeySpec) -> String {
        var parts: [String] = []
        let flags = cocoaModifiers(from: spec.modifiers)
        if flags.contains(.control) { parts.append("⌃") }
        if flags.contains(.option) { parts.append("⌥") }
        if flags.contains(.shift) { parts.append("⇧") }
        if flags.contains(.command) { parts.append("⌘") }
        parts.append(keyName(for: spec.keyCode))
        return parts.joined(separator: " ")
    }

    public static func keyName(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "Return"
        case kVK_ANSI_KeypadEnter: return "Enter"
        case kVK_Tab: return "Tab"
        case kVK_Escape: return "Esc"
        case kVK_Delete: return "Delete"
        case kVK_ForwardDelete: return "FwdDel"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default:
            return "Key(\(keyCode))"
        }
    }
}

private let carbonHotKeyCallback: EventHandlerUPP = { _, event, userData in
    guard let event, let userData else {
        return OSStatus(eventNotHandledErr)
    }

    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )

    guard status == noErr else {
        return status
    }

    let manager = Unmanaged<CarbonHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
    return manager.handleHotKeyEvent(hotKeyID)
}
