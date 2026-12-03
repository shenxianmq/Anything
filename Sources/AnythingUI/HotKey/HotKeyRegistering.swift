import AnythingCore

public protocol HotKeyRegistering: AnyObject {
    func register(spec: HotKeySpec, handler: @escaping @Sendable () -> Void) throws
    func unregister()
}
