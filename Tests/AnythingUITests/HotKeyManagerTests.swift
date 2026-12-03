import AppKit
import AnythingCore
import Carbon
import Testing
@testable import AnythingUI

@Suite("HotKey Manager Tests", .serialized)
struct HotKeyManagerTests {
    private func expectRegistrationFailed(_ operation: () throws -> Void) {
        do {
            try operation()
            Issue.record("Expected HotKeyError.registrationFailed, but registration succeeded")
        } catch let error as HotKeyError {
            guard case .registrationFailed = error else {
                Issue.record("Expected HotKeyError.registrationFailed, got \(error)")
                return
            }
        } catch {
            Issue.record("Expected HotKeyError.registrationFailed, got \(error)")
        }
    }
    @Test("Default hotkey is Option + Space")
    func defaultHotKeyIsOptionSpace() {
        let spec = HotKeySpec.defaultOptionSpace
        #expect(spec.keyCode == UInt32(kVK_Space))
        #expect(spec.modifiers == UInt32(optionKey))
        #expect(CarbonHotKeyManager.displayString(for: spec) == "⌥ Space")
    }

    @Test("NSEvent modifier flags round-trip with Carbon modifiers")
    func modifierConversionRoundTrips() {
        let cocoaFlags: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
        let carbon = CarbonHotKeyManager.carbonModifiers(from: cocoaFlags)
        #expect((carbon & UInt32(controlKey)) != 0)
        #expect((carbon & UInt32(optionKey)) != 0)
        #expect((carbon & UInt32(shiftKey)) != 0)
        #expect((carbon & UInt32(cmdKey)) != 0)

        let roundTripped = CarbonHotKeyManager.cocoaModifiers(from: carbon)
        #expect(roundTripped == cocoaFlags)

        let customSpec = HotKeySpec(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(cmdKey | shiftKey))
        #expect(CarbonHotKeyManager.displayString(for: customSpec) == "⇧ ⌘ F")
    }

    @Test("CarbonHotKeyManager rejects specs with zero modifiers")
    func carbonHotKeyManagerRejectsZeroModifiers() {
        let manager = CarbonHotKeyManager()
        let invalidSpec = HotKeySpec(keyCode: UInt32(kVK_Space), modifiers: 0)

        #expect(throws: HotKeyError.invalidSpec) {
            try manager.register(spec: invalidSpec) {}
        }
        manager.unregister()
    }

    @Test("CarbonHotKeyManager register and unregister lifecycle is clean")
    func carbonHotKeyManagerLifecycle() {
        let manager = CarbonHotKeyManager()
        // Use an unlikely combination to minimize conflict with system shortcuts.
        let spec = HotKeySpec(
            keyCode: UInt32(kVK_F12),
            modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey)
        )
        do {
            try manager.register(spec: spec) {}
        } catch let error as HotKeyError {
            // Even if restricted in a headless runner, only typed HotKeyError is acceptable.
            switch error {
            case .registrationFailed, .eventHandlerInstallationFailed:
                break
            case .invalidSpec:
                Issue.record("Unexpected invalidSpec for full-modifier F12 shortcut")
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        manager.unregister()
        manager.unregister()
    }

    @Test("CarbonHotKeyManager preserves existing working hotkey when switching to a conflicting shortcut fails")
    func failedSwitchPreservesPreviousHotKey() throws {
        let mgr1 = CarbonHotKeyManager()
        let mgr2 = CarbonHotKeyManager()
        let mgr3 = CarbonHotKeyManager()
        defer {
            mgr1.unregister()
            mgr2.unregister()
            mgr3.unregister()
        }

        let specA = HotKeySpec(
            keyCode: UInt32(kVK_F17),
            modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey)
        )
        let specB = HotKeySpec(
            keyCode: UInt32(kVK_F18),
            modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey)
        )

        try mgr1.register(spec: specA) {}
        try mgr2.register(spec: specB) {}
        #expect(mgr1.activeSpec == specA)

        // Switching mgr1 to specB (already owned by mgr2) must fail with registrationFailed (not -9866)
        expectRegistrationFailed {
            try mgr1.register(spec: specB) {}
        }

        // mgr1 must still own specA (in-memory and in Carbon)
        #expect(mgr1.activeSpec == specA)
        expectRegistrationFailed {
            try mgr3.register(spec: specA) {}
        }

        // Re-registering specA on mgr1 updates handler in place without failing
        try mgr1.register(spec: specA) {}
        #expect(mgr1.activeSpec == specA)
    }

    @Test("CarbonHotKeyManager switches cleanly between valid non-conflicting shortcuts and re-registers after unregister")
    func validSwitchReleasesOldAndHoldsNewHotKey() throws {
        let mgr1 = CarbonHotKeyManager()
        let mgr2 = CarbonHotKeyManager()
        defer {
            mgr1.unregister()
            mgr2.unregister()
        }

        let specA = HotKeySpec(
            keyCode: UInt32(kVK_F17),
            modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey)
        )
        let specB = HotKeySpec(
            keyCode: UInt32(kVK_F19),
            modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey)
        )
        let specC = HotKeySpec(
            keyCode: UInt32(kVK_F16),
            modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey)
        )

        try mgr1.register(spec: specA) {}
        #expect(mgr1.activeSpec == specA)

        // Switching to a valid non-conflicting shortcut must reuse the existing EventHandlerRef
        try mgr1.register(spec: specB) {}
        #expect(mgr1.activeSpec == specB)

        // specA must now be released and claimable by another manager
        try mgr2.register(spec: specA) {}
        #expect(mgr2.activeSpec == specA)

        // specB must remain held by mgr1
        expectRegistrationFailed {
            try mgr2.register(spec: specB) {}
        }
        #expect(mgr2.activeSpec == specA)

        // Switching again to specC works and releases specB
        try mgr1.register(spec: specC) {}
        #expect(mgr1.activeSpec == specC)
        mgr2.unregister()
        try mgr2.register(spec: specB) {}
        #expect(mgr2.activeSpec == specB)

        // unregister() cleans up both hotKeyRef and eventHandlerRef so re-registering works cleanly
        mgr1.unregister()
        #expect(mgr1.activeSpec == nil)
        try mgr1.register(spec: specA) {}
        #expect(mgr1.activeSpec == specA)
    }

    @Test("CarbonHotKeyManager serializes concurrent initial registrations without -9866 race")
    func concurrentRegisterDoesNotRaceEventHandlerInstallation() async throws {
        let mgr = CarbonHotKeyManager()
        defer { mgr.unregister() }

        let specA = HotKeySpec(
            keyCode: UInt32(kVK_F17),
            modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey)
        )
        let specB = HotKeySpec(
            keyCode: UInt32(kVK_F19),
            modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey)
        )

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try mgr.register(spec: specA) {}
            }
            group.addTask {
                try mgr.register(spec: specB) {}
            }
            try await group.waitForAll()
        }

        #expect(mgr.activeSpec == specA || mgr.activeSpec == specB)
    }
}
