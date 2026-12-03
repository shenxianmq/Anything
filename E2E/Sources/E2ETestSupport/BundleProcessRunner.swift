import AppKit
import Foundation

public struct CommandResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
}

public enum BundleProcessRunner {
    public static func appBundleURL(repoRoot: URL) -> URL {
        repoRoot.appendingPathComponent("Anything.app", isDirectory: true)
    }

    public static func runTool(_ executablePath: String, arguments: [String]) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()
        let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return CommandResult(exitCode: process.terminationStatus, stdout: out, stderr: err)
    }

    public static func loadInfoPlist(appURL: URL) throws -> [String: Any] {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let obj = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let dict = obj as? [String: Any] else {
            throw NSError(
                domain: "BundleProcessRunner",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Info.plist is not a dictionary"]
            )
        }
        return dict
    }

    public static func verifyLaunchAsAccessoryApp(
        appURL: URL,
        settingsPath: URL,
        snapshotPath: URL,
        dwellSeconds: TimeInterval = 1.2
    ) async throws -> (activationPolicy: NSApplication.ActivationPolicy?, stayedAlive: Bool, terminatedCleanly: Bool) {
        let executable = appURL.appendingPathComponent("Contents/MacOS/Anything")
        let process = Process()
        process.executableURL = executable
        var env = ProcessInfo.processInfo.environment
        env["ANYTHING_SETTINGS_PATH"] = settingsPath.path
        env["ANYTHING_INDEX_SNAPSHOT_PATH"] = snapshotPath.path
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        try process.run()
        defer {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }

        let pid = process.processIdentifier
        var policy: NSApplication.ActivationPolicy?
        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            if let runningApp = NSRunningApplication(processIdentifier: pid) {
                policy = runningApp.activationPolicy
                if policy == .accessory {
                    break
                }
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        try? await Task.sleep(nanoseconds: UInt64(dwellSeconds * 1_000_000_000))
        let stayedAlive = process.isRunning

        process.terminate()
        let exitDeadline = Date().addingTimeInterval(3.0)
        while process.isRunning && Date() < exitDeadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let terminatedCleanly = !process.isRunning

        return (policy, stayedAlive, terminatedCleanly)
    }
}
