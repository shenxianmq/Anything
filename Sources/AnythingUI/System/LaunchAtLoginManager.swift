import Foundation
import ServiceManagement

public enum LaunchAtLoginStatus: Sendable, Equatable {
    case notRegistered
    case enabled
    case requiresApproval
    case notFound
}

public enum LaunchAtLoginError: LocalizedError, Equatable {
    case notRunningFromAppBundle
    case moveToApplicationsRequired
    case approvalOrPermissionDenied(isEnabling: Bool)

    public var errorDescription: String? {
        switch self {
        case .notRunningFromAppBundle:
            return "当前未从 Anything.app 运行，无法修改登录启动设置。"
        case .moveToApplicationsRequired:
            return "请先将 Anything.app 移至「应用程序」文件夹后再试。"
        case .approvalOrPermissionDenied(let isEnabling):
            if isEnabling {
                return "系统拒绝了登录项注册，请在「系统设置 → 通用 → 登录项」中允许 Anything。"
            }
            return "无法自动移除系统登录项，请在「系统设置 → 通用 → 登录项」中手动关闭 Anything。"
        }
    }
}

public protocol LaunchAtLoginManaging: Sendable {
    var isRunningFromAppBundle: Bool { get }
    var status: LaunchAtLoginStatus { get }
    func setEnabled(_ enabled: Bool) throws
    func openSystemSettings()
}

public struct LiveLaunchAtLoginManager: LaunchAtLoginManaging, Sendable {
    public init() {}

    public var isRunningFromAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    public var status: LaunchAtLoginStatus {
        Self.mapStatus(SMAppService.mainApp.status)
    }

    public func setEnabled(_ enabled: Bool) throws {
        guard isRunningFromAppBundle else {
            throw LaunchAtLoginError.notRunningFromAppBundle
        }

        let service = SMAppService.mainApp
        let current = Self.mapStatus(service.status)

        if enabled {
            if current == .enabled || current == .requiresApproval {
                return
            }
            do {
                try service.register()
            } catch {
                let updated = Self.mapStatus(service.status)
                if updated == .enabled || updated == .requiresApproval {
                    return
                }
                throw Self.mapError(error, isEnabling: true, bundlePath: Bundle.main.bundlePath)
            }
        } else {
            // Calling unregister() when status is .notFound or .notRegistered throws
            // SMAppServiceErrorDomain Code=1 ("Operation not permitted") on macOS.
            guard current == .enabled || current == .requiresApproval else {
                return
            }
            do {
                try service.unregister()
            } catch {
                let updated = Self.mapStatus(service.status)
                if updated == .notRegistered || updated == .notFound {
                    return
                }
                throw Self.mapError(error, isEnabling: false, bundlePath: Bundle.main.bundlePath)
            }
        }
    }

    public func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private static func mapStatus(_ raw: SMAppService.Status) -> LaunchAtLoginStatus {
        switch raw {
        case .notRegistered:
            return .notRegistered
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .notFound
        @unknown default:
            return .notFound
        }
    }

    private static func mapError(_ error: Error, isEnabling: Bool, bundlePath: String) -> Error {
        let nsError = error as NSError
        let isPermissionError =
            (nsError.domain == "SMAppServiceErrorDomain" && (nsError.code == 1 || nsError.code == kSMErrorLaunchDeniedByUser))
            || (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(EPERM))

        guard isPermissionError else {
            return error
        }

        if isEnabling && !isInApplicationsDirectory(bundlePath) {
            return LaunchAtLoginError.moveToApplicationsRequired
        }
        return LaunchAtLoginError.approvalOrPermissionDenied(isEnabling: isEnabling)
    }

    private static func isInApplicationsDirectory(_ path: String) -> Bool {
        let userApplications = NSHomeDirectory() + "/Applications/"
        return path.hasPrefix("/Applications/") || path.hasPrefix(userApplications)
    }
}
