import AnythingCore
import AnythingUI
import Foundation

public final class MockHotKeyManager: HotKeyRegistering, @unchecked Sendable {
    private let lock = NSLock()
    public private(set) var registeredSpecs: [HotKeySpec] = []
    public private(set) var registerCount: Int = 0
    public private(set) var unregisterCount: Int = 0
    public var errorToThrow: Error?
    private var activeHandler: (@Sendable () -> Void)?

    public init() {}

    public func register(spec: HotKeySpec, handler: @escaping @Sendable () -> Void) throws {
        if let errorToThrow {
            throw errorToThrow
        }
        lock.withLock {
            registeredSpecs.append(spec)
            registerCount += 1
            activeHandler = handler
        }
    }

    public func unregister() {
        lock.withLock {
            unregisterCount += 1
            activeHandler = nil
        }
    }

    public func trigger() {
        let handler = lock.withLock { activeHandler }
        handler?()
    }

    public var isRegistered: Bool {
        lock.withLock { activeHandler != nil }
    }
}
