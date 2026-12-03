import AppKit
import Observation

@MainActor
@Observable
final class CopyPathFeedback {
    private(set) var didCopy: Bool = false

    @ObservationIgnored
    private var resetTask: Task<Void, Never>?

    func copy(_ path: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(path, forType: .string)
        trigger()
    }

    func trigger() {
        didCopy = true
        resetTask?.cancel()
        resetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.didCopy = false
        }
    }

    func reset() {
        resetTask?.cancel()
        resetTask = nil
        didCopy = false
    }
}
