import AnythingCore
import Foundation
import Observation

@MainActor
@Observable
public final class AppConfigStore {
    public let settingsStore: any SettingsStoring
    public private(set) var config: SearchConfig
    public private(set) var loadError: Error?

    private struct Observer {
        let id: UUID
        weak var owner: AnyObject?
        let hasOwner: Bool
        let handler: (SearchConfig, SearchConfig) -> Void
    }

    @ObservationIgnored
    private var observers: [Observer] = []

    public init(settingsStore: any SettingsStoring = JSONSettingsStore()) {
        self.settingsStore = settingsStore
        do {
            self.config = try settingsStore.load()
            self.loadError = nil
        } catch {
            self.config = .default
            self.loadError = error
        }
    }

    @discardableResult
    public func update(_ mutate: (inout SearchConfig) -> Void) -> Result<SearchConfig, Error> {
        if let loadError {
            return .failure(loadError)
        }

        let previous = config
        var candidate = previous
        mutate(&candidate)
        guard candidate != previous else {
            return .success(previous)
        }

        do {
            try settingsStore.save(candidate)
            config = candidate
            notifyObservers(previous: previous, current: candidate)
            return .success(candidate)
        } catch {
            config = previous
            return .failure(error)
        }
    }

    @discardableResult
    public func reload() -> Result<SearchConfig, Error> {
        do {
            let loaded = try settingsStore.load()
            let previous = config
            config = loaded
            loadError = nil
            if loaded != previous {
                notifyObservers(previous: previous, current: loaded)
            }
            return .success(loaded)
        } catch {
            loadError = error
            return .failure(error)
        }
    }

    public func addObserver(
        owner: AnyObject,
        _ handler: @escaping (SearchConfig, SearchConfig) -> Void
    ) {
        pruneDeadObservers()
        observers.append(Observer(id: UUID(), owner: owner, hasOwner: true, handler: handler))
    }

    public func addObserver(
        owner: AnyObject,
        _ handler: @escaping (SearchConfig) -> Void
    ) {
        addObserver(owner: owner) { _, newConfig in
            handler(newConfig)
        }
    }

    @discardableResult
    public func addObserver(_ handler: @escaping (SearchConfig) -> Void) -> UUID {
        pruneDeadObservers()
        let id = UUID()
        observers.append(Observer(id: id, owner: nil, hasOwner: false) { _, newConfig in
            handler(newConfig)
        })
        return id
    }

    public func removeObserver(_ id: UUID) {
        observers.removeAll { $0.id == id }
    }

    private func pruneDeadObservers() {
        observers.removeAll { $0.hasOwner && $0.owner == nil }
    }

    private func notifyObservers(previous: SearchConfig, current: SearchConfig) {
        pruneDeadObservers()
        let activeObservers = observers
        for observer in activeObservers {
            if observer.hasOwner && observer.owner == nil {
                continue
            }
            observer.handler(previous, current)
        }
    }
}
