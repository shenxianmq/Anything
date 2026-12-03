import CoreServices
import Darwin
import Foundation
import os

public final class FSEventsWatcher: @unchecked Sendable {
    public typealias ChangeHandler = @Sendable (_ affectedFolderPaths: Set<String>) -> Void
    typealias BatchChangeHandler = @Sendable (_ batch: ChangeBatch) -> Void

    static let maxIncrementalPathsPerRoot = 256

    struct ChangeBatch: Sendable, Equatable {
        var fullRescanRoots: Set<String> = []
        var changedPathsByRoot: [String: Set<String>] = [:]

        var affectedRoots: Set<String> {
            var roots = fullRescanRoots
            roots.formUnion(changedPathsByRoot.keys)
            return roots
        }

        var isEmpty: Bool {
            fullRescanRoots.isEmpty && changedPathsByRoot.isEmpty
        }

        mutating func merge(_ other: ChangeBatch) {
            for root in other.fullRescanRoots {
                fullRescanRoots.insert(root)
                changedPathsByRoot.removeValue(forKey: root)
            }
            for (root, paths) in other.changedPathsByRoot {
                if fullRescanRoots.contains(root) {
                    continue
                }
                var existing = changedPathsByRoot[root] ?? []
                existing.formUnion(paths)
                if existing.count > FSEventsWatcher.maxIncrementalPathsPerRoot {
                    fullRescanRoots.insert(root)
                    changedPathsByRoot.removeValue(forKey: root)
                } else {
                    changedPathsByRoot[root] = existing
                }
            }
        }
    }

    private struct RootMapping: Sendable, Equatable {
        let canonicalRoot: String
        let configuredRoot: String
        let matchRoots: [String]
    }

    private final class WeakCallbackBox: @unchecked Sendable {
        private let cancelLock = OSAllocatedUnfairLock(initialState: false)
        weak var owner: FSEventsWatcher?

        init(owner: FSEventsWatcher) {
            self.owner = owner
        }

        func cancel() {
            cancelLock.withLock { $0 = true }
        }

        var isCancelled: Bool {
            cancelLock.withLock { $0 }
        }
    }

    private let queue = DispatchQueue(label: "com.shenxian.Anything.FSEventsWatcher", qos: .utility)
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let debounceInterval: TimeInterval
    private let maxWaitInterval: TimeInterval
    private let onBatchChange: BatchChangeHandler

    // Mutable state isolated to `queue`
    private var stream: FSEventStreamRef?
    private var activeBox: WeakCallbackBox?
    private var rootMappings: [RootMapping] = []
    private var exclusionMatcher = ExclusionMatcher(rules: ExclusionRules())
    private var ignoredExactPaths: Set<String> = []
    private var ignoredDirPrefixes: [String] = []
    private var ignoredAtomicFilePrefixes: [String] = []
    private var ignoredSiblingParentDirs: Set<String> = []
    private var pendingBatch = ChangeBatch()
    private var debounceWorkItem: DispatchWorkItem?
    private var batchStartedAt: DispatchTime?
    private var isStopped = false

    public convenience init(
        debounceInterval: TimeInterval = 0.15,
        onChange: @escaping ChangeHandler
    ) {
        self.init(batchDebounceInterval: debounceInterval) { batch in
            let affectedRoots = batch.affectedRoots
            if !affectedRoots.isEmpty {
                onChange(affectedRoots)
            }
        }
    }

    init(
        batchDebounceInterval debounceInterval: TimeInterval = 0.15,
        onBatchChange: @escaping BatchChangeHandler
    ) {
        let clampedDebounce = max(0.02, debounceInterval)
        self.debounceInterval = clampedDebounce
        self.maxWaitInterval = max(clampedDebounce * 4.0, 1.5)
        self.onBatchChange = onBatchChange
        self.queue.setSpecific(key: queueKey, value: 1)
    }

    deinit {
        stop()
    }

    public func updateWatchedPaths(_ folderPaths: [String]) {
        let mappings = Self.buildMappings(for: folderPaths)
        performOnQueueSync {
            guard !self.isStopped else { return }
            self.rebuildStream(with: mappings)
        }
    }

    func updateConfiguration(
        watchedPaths folderPaths: [String],
        exclusions: ExclusionRules,
        ignoredPaths: [String] = []
    ) {
        let mappings = Self.buildMappings(for: folderPaths)
        let matcher = ExclusionMatcher(rules: exclusions)
        let (exactSet, dirPrefixes, atomicPrefixes, siblingParents) = Self.buildIgnoredFilters(for: ignoredPaths)

        performOnQueueSync {
            guard !self.isStopped else { return }
            self.exclusionMatcher = matcher
            self.ignoredExactPaths = exactSet
            self.ignoredDirPrefixes = dirPrefixes
            self.ignoredAtomicFilePrefixes = atomicPrefixes
            self.ignoredSiblingParentDirs = siblingParents

            if self.rootMappings != mappings || (self.stream == nil && !mappings.isEmpty) {
                self.rebuildStream(with: mappings)
            }
        }
    }

    public func stop() {
        performOnQueueSync {
            self.isStopped = true
            self.debounceWorkItem?.cancel()
            self.debounceWorkItem = nil
            self.batchStartedAt = nil
            self.pendingBatch = ChangeBatch()
            self.teardownStreamOnQueue()
        }
    }

    // MARK: - Queue-Isolated Helpers

    private func performOnQueueSync(_ block: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            block()
        } else {
            queue.sync(execute: block)
        }
    }

    private func rebuildStream(with mappings: [RootMapping]) {
        teardownStreamOnQueue()
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        batchStartedAt = nil
        pendingBatch = ChangeBatch()
        rootMappings = mappings

        let watchPaths = Array(Set(mappings.map(\.canonicalRoot))).sorted()
        guard !watchPaths.isEmpty else { return }

        let box = WeakCallbackBox(owner: self)
        activeBox = box

        let retainCB: CFAllocatorRetainCallBack = { info in
            guard let info else { return nil }
            _ = Unmanaged<WeakCallbackBox>.fromOpaque(info).retain()
            return UnsafeRawPointer(info)
        }
        let releaseCB: CFAllocatorReleaseCallBack = { info in
            guard let info else { return }
            Unmanaged<WeakCallbackBox>.fromOpaque(info).release()
        }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(box).toOpaque(),
            retain: retainCB,
            release: releaseCB,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, clientCallBackInfo, numEvents, eventPaths, eventFlags, _ in
            autoreleasepool {
                guard let clientCallBackInfo else { return }
                let box = Unmanaged<WeakCallbackBox>.fromOpaque(clientCallBackInfo).takeUnretainedValue()
                guard !box.isCancelled, let owner = box.owner else { return }

                let pathArray = unsafeBitCast(eventPaths, to: NSArray.self)
                var pairs: [(String, FSEventStreamEventFlags)] = []
                pairs.reserveCapacity(numEvents)
                for idx in 0..<numEvents {
                    if let path = pathArray[idx] as? String {
                        pairs.append((path, eventFlags[idx]))
                    }
                }
                owner.handleRawEventsOnQueue(pairs)
            }
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
        )
        let latency = min(debounceInterval, 0.25)

        guard let createdStream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            watchPaths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else {
            box.cancel()
            activeBox = nil
            return
        }

        FSEventStreamSetDispatchQueue(createdStream, queue)
        if FSEventStreamStart(createdStream) {
            stream = createdStream
        } else {
            box.cancel()
            FSEventStreamInvalidate(createdStream)
            FSEventStreamRelease(createdStream)
            activeBox = nil
        }
    }

    private func teardownStreamOnQueue() {
        activeBox?.cancel()
        activeBox = nil
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }

    private func handleRawEventsOnQueue(_ events: [(String, FSEventStreamEventFlags)]) {
        autoreleasepool {
            guard !isStopped, !rootMappings.isEmpty else { return }

            let rescanMask = FSEventStreamEventFlags(
                kFSEventStreamEventFlagMustScanSubDirs
                    | kFSEventStreamEventFlagKernelDropped
                    | kFSEventStreamEventFlagUserDropped
                    | kFSEventStreamEventFlagRootChanged
            )
            let rootStructuralMask = FSEventStreamEventFlags(
                kFSEventStreamEventFlagItemRemoved
                    | kFSEventStreamEventFlagItemRenamed
                    | kFSEventStreamEventFlagMount
                    | kFSEventStreamEventFlagUnmount
            )
            let isDirFlag = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)

            var matchedAny = false

            for (rawPath, flags) in events {
                let standardized = Self.normalizeEventPath(rawPath)
                let isRescanEvent = (flags & rescanMask) != 0

                if !isRescanEvent && isIgnoredPathOnQueue(standardized) {
                    continue
                }

                var eventMatchedRoot = false
                for mapping in rootMappings {
                    guard let matchedRoot = mapping.matchRoots.first(where: { Self.path(standardized, isWithin: $0) }) else {
                        continue
                    }
                    eventMatchedRoot = true

                    if isRescanEvent {
                        pendingBatch.fullRescanRoots.insert(mapping.configuredRoot)
                        pendingBatch.changedPathsByRoot.removeValue(forKey: mapping.configuredRoot)
                        matchedAny = true
                        continue
                    }

                    let relativePath = Self.relativePath(standardized, within: matchedRoot)
                    if relativePath.isEmpty {
                        if (flags & rootStructuralMask) != 0 {
                            pendingBatch.fullRescanRoots.insert(mapping.configuredRoot)
                            pendingBatch.changedPathsByRoot.removeValue(forKey: mapping.configuredRoot)
                            matchedAny = true
                        }
                        continue
                    }

                    let canonicalEventPath: String
                    if mapping.canonicalRoot == "/" {
                        canonicalEventPath = "/" + relativePath
                    } else {
                        canonicalEventPath = mapping.canonicalRoot + "/" + relativePath
                    }

                    let isDirectory = (flags & isDirFlag) != 0
                    let name: String
                    if let lastSlash = relativePath.lastIndex(of: "/") {
                        name = String(relativePath[relativePath.index(after: lastSlash)...])
                    } else {
                        name = relativePath
                    }

                    let nameLower = StringNormalization.precomposedLower(name)
                    let canonicalPathLower = StringNormalization.precomposedLower(canonicalEventPath)
                    let relativePathLower = StringNormalization.precomposedLower(relativePath)

                    if exclusionMatcher.isExcludedPrecomputed(
                        normalizedPathLower: canonicalPathLower,
                        canonicalPathLower: canonicalPathLower,
                        nameLower: nameLower,
                        isDirectory: isDirectory,
                        relativePathLower: relativePathLower
                    ) {
                        continue
                    }

                    if !pendingBatch.fullRescanRoots.contains(mapping.configuredRoot) {
                        var set = pendingBatch.changedPathsByRoot[mapping.configuredRoot] ?? []
                        set.insert(canonicalEventPath)
                        if set.count > Self.maxIncrementalPathsPerRoot {
                            pendingBatch.fullRescanRoots.insert(mapping.configuredRoot)
                            pendingBatch.changedPathsByRoot.removeValue(forKey: mapping.configuredRoot)
                        } else {
                            pendingBatch.changedPathsByRoot[mapping.configuredRoot] = set
                        }
                    }
                    matchedAny = true
                }

                if !eventMatchedRoot, isRescanEvent {
                    for mapping in rootMappings {
                        pendingBatch.fullRescanRoots.insert(mapping.configuredRoot)
                        pendingBatch.changedPathsByRoot.removeValue(forKey: mapping.configuredRoot)
                    }
                    matchedAny = true
                }
            }

            guard matchedAny, !pendingBatch.isEmpty else { return }
            scheduleTrailingDebounceOnQueue()
        }
    }

    private func scheduleTrailingDebounceOnQueue() {
        let now = DispatchTime.now()
        if batchStartedAt == nil {
            batchStartedAt = now
        }

        let elapsedNanos = now.uptimeNanoseconds &- (batchStartedAt?.uptimeNanoseconds ?? now.uptimeNanoseconds)
        let elapsedSeconds = Double(elapsedNanos) / 1_000_000_000.0
        let remainingMaxWait = maxWaitInterval - elapsedSeconds

        if remainingMaxWait <= 0 {
            debounceWorkItem?.cancel()
            debounceWorkItem = nil
            flushPendingBatchOnQueue()
            return
        }

        let delay = min(debounceInterval, remainingMaxWait)
        debounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.isStopped else { return }
            self.flushPendingBatchOnQueue()
        }
        debounceWorkItem = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func flushPendingBatchOnQueue() {
        debounceWorkItem = nil
        batchStartedAt = nil
        guard !pendingBatch.isEmpty else { return }
        let drained = pendingBatch
        pendingBatch = ChangeBatch()
        onBatchChange(drained)
    }

    private func isIgnoredPathOnQueue(_ standardizedPath: String) -> Bool {
        if ignoredExactPaths.contains(standardizedPath) {
            return true
        }
        for prefix in ignoredDirPrefixes where standardizedPath.hasPrefix(prefix) {
            return true
        }
        // Ignore Foundation `.atomic` sibling staging files (`<file>.sb-...` and `.dat.nosync...`).
        for atomicPrefix in ignoredAtomicFilePrefixes where standardizedPath.hasPrefix(atomicPrefix) {
            return true
        }
        if !ignoredSiblingParentDirs.isEmpty,
           let lastSlash = standardizedPath.lastIndex(of: "/") {
            let filename = standardizedPath[standardizedPath.index(after: lastSlash)...]
            if filename.hasPrefix(".dat.nosync") {
                let parent = lastSlash == standardizedPath.startIndex
                    ? "/"
                    : String(standardizedPath[..<lastSlash])
                if ignoredSiblingParentDirs.contains(parent) {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Path Normalization Helpers

    private static func buildMappings(for folderPaths: [String]) -> [RootMapping] {
        folderPaths.compactMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let configured = IndexedFolder.normalizePath(trimmed)
            guard !configured.isEmpty else { return nil }
            var st = stat()
            guard stat(configured, &st) == 0,
                  (st.st_mode & S_IFMT) == S_IFDIR else {
                return nil
            }
            let canonical = ExclusionMatcher.canonicalPath(configured)
            let matchRoots = ExclusionMatcher.pathVariants(for: configured)
            return RootMapping(
                canonicalRoot: canonical,
                configuredRoot: configured,
                matchRoots: matchRoots
            )
        }
    }

    private static func buildIgnoredFilters(
        for ignoredPaths: [String]
    ) -> (exact: Set<String>, dirPrefixes: [String], atomicFilePrefixes: [String], siblingParents: Set<String>) {
        var exact: Set<String> = []
        var prefixSet: Set<String> = []
        var atomicPrefixSet: Set<String> = []
        var siblingParents: Set<String> = []

        for raw in ignoredPaths {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let normalized = IndexedFolder.normalizePath(trimmed)
            guard !normalized.isEmpty else { continue }

            var variants = Set(ExclusionMatcher.pathVariants(for: normalized))
            variants.insert(resolveExistingAncestorPath(normalized))

            for variant in variants where !variant.isEmpty {
                exact.insert(variant)
                prefixSet.insert(variant == "/" ? "/" : (variant + "/"))
                atomicPrefixSet.insert(variant + ".sb-")
                if let lastSlash = variant.lastIndex(of: "/"), lastSlash > variant.startIndex {
                    siblingParents.insert(String(variant[..<lastSlash]))
                }
            }
        }

        return (exact, Array(prefixSet), Array(atomicPrefixSet), siblingParents)
    }

    private static func resolveExistingAncestorPath(_ path: String) -> String {
        if let resolved = Darwin.realpath(path, nil) {
            defer { free(resolved) }
            return normalizeEventPath(String(cString: resolved))
        }
        var current = path
        var tailComponents: [String] = []
        while let slashIdx = current.lastIndex(of: "/"), slashIdx > current.startIndex {
            let component = String(current[current.index(after: slashIdx)...])
            tailComponents.append(component)
            current = String(current[..<slashIdx])
            if let resolved = Darwin.realpath(current, nil) {
                defer { free(resolved) }
                var base = normalizeEventPath(String(cString: resolved))
                for piece in tailComponents.reversed() {
                    base = (base == "/") ? ("/" + piece) : (base + "/" + piece)
                }
                return base
            }
        }
        return path
    }

    private static func normalizeEventPath(_ rawPath: String) -> String {
        if rawPath.contains("/./") || rawPath.contains("/../") || rawPath.hasSuffix("/.") || rawPath.hasSuffix("/..") {
            return URL(fileURLWithPath: rawPath).standardized.path
        }
        var result = rawPath
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func path(_ path: String, isWithin root: String) -> Bool {
        if path == root || root == "/" { return true }
        return path.hasPrefix(root + "/")
    }

    private static func relativePath(_ fullPath: String, within root: String) -> String {
        if fullPath == root {
            return ""
        }
        if root == "/" {
            return String(fullPath.dropFirst())
        }
        return String(fullPath.dropFirst(root.count + 1))
    }
}
