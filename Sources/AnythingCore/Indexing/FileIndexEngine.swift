import Darwin
import Foundation
import os

public final class FileIndexEngine: FileIndexManaging, @unchecked Sendable {
    struct DebugMetrics: Sendable, Equatable {
        var fullScanCount: Int = 0
        var incrementalReconcileCount: Int = 0
        var maxConcurrentScansPerFolder: Int = 0
        var snapshotSaveCount: Int = 0
        var hasPendingSnapshotSave: Bool = false
    }

    private struct ReadState: Sendable {
        var buckets: [CompactFolderIndex] = []
        var totalCount: Int = 0
    }

    private struct PendingFSEventsState: Sendable {
        var batch = FSEventsWatcher.ChangeBatch()
        var drainTask: Task<Void, Never>?
        var isStopped = false
    }

    private final class SnapshotWriteCoordinator: @unchecked Sendable {
        private let store: IndexSnapshotStore
        private let writeQueue = DispatchQueue(
            label: "com.shenxian.Anything.SnapshotWriter",
            qos: .utility
        )
        private let latestSeqLock = OSAllocatedUnfairLock(initialState: UInt64(0))

        init(store: IndexSnapshotStore) {
            self.store = store
        }

        func snapshotFileExists() -> Bool {
            FileManager.default.fileExists(atPath: store.fileURL.path)
        }

        func nextSequence() -> UInt64 {
            latestSeqLock.withLock { seq in
                seq &+= 1
                return seq
            }
        }

        func writeCompact(_ snapshot: CompactIndexSnapshot, sequence: UInt64) async -> Bool {
            await withCheckedContinuation { continuation in
                writeQueue.async { [store, latestSeqLock] in
                    let latest = latestSeqLock.withLock { $0 }
                    var didWrite = false
                    if sequence == latest {
                        if (try? store.saveCompact(snapshot)) != nil {
                            didWrite = true
                        }
                    }
                    continuation.resume(returning: didWrite)
                }
            }
        }
    }

    private actor Coordinator {
        private enum FolderWorkKind {
            case fullScan
            case incrementalReconcile
        }

        private struct InFlightFolderWork {
            let kind: FolderWorkKind
            let task: Task<Bool, Never>
            let startedAtVersion: UInt64
            var activeWaiters: Int
        }

        private struct IncrementalDelta: Sendable {
            var removedExact: Set<String> = []
            var removedPrefixes: [String] = []
            var upsertedByPath: [String: FileEntry] = [:]

            var isEmpty: Bool {
                removedExact.isEmpty && removedPrefixes.isEmpty && upsertedByPath.isEmpty
            }
        }

        private var folders: [IndexedFolder]
        private var exclusions: ExclusionRules
        private var bucketsByFolder: [String: CompactFolderIndex]
        private var foldersOverlap: Bool
        private var version: UInt64 = 0
        private var configVersion: UInt64 = 0
        private var contentVersion: UInt64 = 0
        private var lastPersistedContentVersion: UInt64 = 0
        private var hasPendingSnapshotSave: Bool = false
        private var syncedExclusions: ExclusionRules?
        private var syncedFolderPaths: Set<String>
        private var lastAppliedVersionByFolder: [String: UInt64] = [:]
        private var inFlightWorkByFolder: [String: InFlightFolderWork] = [:]
        private var debouncedSaveTask: Task<Void, Never>?
        private var isShutDown = false

        // Diagnostics for single-flight and incremental verification
        private var activeScanCountByFolder: [String: Int] = [:]
        private var metrics = DebugMetrics()

        private let scanner: DirectoryScanner
        private let snapshotWriter: SnapshotWriteCoordinator
        private let snapshotSaveDebounceSeconds: TimeInterval
        private let onPublish: @Sendable ([CompactFolderIndex], Int) -> Void
        private let onUpdateWatch: @Sendable ([String], ExclusionRules) -> Void

        init(
            folders: [IndexedFolder],
            exclusions: ExclusionRules,
            bucketsByFolder: [String: CompactFolderIndex],
            didLoadSnapshot: Bool,
            scanner: DirectoryScanner,
            snapshotWriter: SnapshotWriteCoordinator,
            snapshotSaveDebounceSeconds: TimeInterval = 300.0,
            onPublish: @escaping @Sendable ([CompactFolderIndex], Int) -> Void,
            onUpdateWatch: @escaping @Sendable ([String], ExclusionRules) -> Void
        ) {
            self.folders = folders
            self.exclusions = exclusions
            self.bucketsByFolder = bucketsByFolder
            self.foldersOverlap = Self.hasOverlappingFolders(folders)
            self.syncedExclusions = didLoadSnapshot ? exclusions : nil
            self.syncedFolderPaths = didLoadSnapshot ? Set(bucketsByFolder.keys) : []
            self.scanner = scanner
            self.snapshotWriter = snapshotWriter
            self.snapshotSaveDebounceSeconds = snapshotSaveDebounceSeconds
            self.onPublish = onPublish
            self.onUpdateWatch = onUpdateWatch
        }

        func shutdown() {
            isShutDown = true
            cancelDebouncedSave()
            for (_, work) in inFlightWorkByFolder {
                work.task.cancel()
            }
            inFlightWorkByFolder.removeAll()
        }

        func debugMetrics() -> DebugMetrics {
            var current = metrics
            current.hasPendingSnapshotSave = hasPendingSnapshotSave
            return current
        }

        func hasMatchingSnapshot(
            for targetFolders: [IndexedFolder],
            exclusions targetExclusions: ExclusionRules
        ) -> Bool {
            let cleanFolders = Self.deduplicateFolders(targetFolders)
            guard !cleanFolders.isEmpty else { return false }
            guard snapshotWriter.snapshotFileExists() else { return false }
            guard self.folders.map(\.path) == cleanFolders.map(\.path) else { return false }
            guard self.exclusions == targetExclusions else { return false }
            guard self.syncedExclusions == targetExclusions else { return false }
            let targetPathSet = Set(cleanFolders.map(\.path))
            guard targetPathSet.isSubset(of: self.syncedFolderPaths) else { return false }
            let totalEntries = cleanFolders.reduce(0) { $0 + (bucketsByFolder[$1.path]?.liveCount ?? 0) }
            return totalEntries > 0
        }

        func flushPendingSnapshot() async {
            cancelDebouncedSave()
            guard !isShutDown else { return }
            guard hasPendingSnapshotSave || lastPersistedContentVersion != contentVersion else {
                return
            }
            await persistSnapshotOffActor()
        }

        private func allocateVersion() -> UInt64 {
            version &+= 1
            return version
        }

        private func publishNow() {
            let published = Self.publishBuckets(
                bucketsByFolder,
                orderedFolders: folders,
                foldersOverlap: foldersOverlap
            )
            onPublish(published.buckets, published.totalCount)
        }

        private func cancelDebouncedSave() {
            debouncedSaveTask?.cancel()
            debouncedSaveTask = nil
        }

        private func scheduleDebouncedSnapshotSave() {
            guard !isShutDown else { return }
            cancelDebouncedSave()
            let delaySeconds = snapshotSaveDebounceSeconds
            debouncedSaveTask = Task(priority: .utility) { [weak self] in
                let nanos = UInt64(max(0.05, delaySeconds) * 1_000_000_000.0)
                try? await Task.sleep(nanoseconds: nanos)
                guard !Task.isCancelled else { return }
                await self?.flushDebouncedSnapshotSave()
            }
        }

        private func flushDebouncedSnapshotSave() async {
            debouncedSaveTask = nil
            guard !isShutDown else { return }
            guard hasPendingSnapshotSave || lastPersistedContentVersion != contentVersion else {
                return
            }
            await persistSnapshotOffActor()
        }

        private func persistSnapshotImmediately() async {
            cancelDebouncedSave()
            guard !isShutDown else { return }
            await persistSnapshotOffActor()
        }

        private func persistSnapshotOffActor() async {
            let targetContentVersion = contentVersion
            let seq = snapshotWriter.nextSequence()
            let snapshot = CompactIndexSnapshot(
                folders: folders,
                exclusions: exclusions,
                bucketsByFolder: bucketsByFolder
            )
            let didWrite = await snapshotWriter.writeCompact(snapshot, sequence: seq)
            if didWrite {
                metrics.snapshotSaveCount += 1
                if contentVersion == targetContentVersion {
                    lastPersistedContentVersion = targetContentVersion
                    hasPendingSnapshotSave = false
                }
            }
        }

        // MARK: - Configuration & Explicit Indexing

        func updateConfiguration(folders: [IndexedFolder], exclusions: ExclusionRules) async {
            let cleanFolders = Self.deduplicateFolders(folders)
            let exclusionsChanged = (self.exclusions != exclusions)
            let folderPathsChanged = (self.folders.map(\.path) != cleanFolders.map(\.path))
            let metadataChanged = (self.folders != cleanFolders)

            guard folderPathsChanged || exclusionsChanged || metadataChanged else {
                return
            }

            self.folders = cleanFolders
            contentVersion &+= 1
            hasPendingSnapshotSave = true

            guard folderPathsChanged || exclusionsChanged else {
                await persistSnapshotImmediately()
                return
            }

            configVersion &+= 1
            let appliedVersion = allocateVersion()
            let validPaths = Set(cleanFolders.map(\.path))
            self.exclusions = exclusions
            self.foldersOverlap = Self.hasOverlappingFolders(cleanFolders)
            bucketsByFolder = bucketsByFolder.filter { validPaths.contains($0.key) }
            syncedFolderPaths.formIntersection(validPaths)
            if exclusionsChanged {
                syncedExclusions = nil
            }
            lastAppliedVersionByFolder = Dictionary(
                uniqueKeysWithValues: cleanFolders.map { ($0.path, appliedVersion) }
            )

            // Cancel stale in-flight scans for removed folders (or all folders when exclusions change)
            for (folderPath, work) in inFlightWorkByFolder {
                if exclusionsChanged || !validPaths.contains(folderPath) {
                    work.task.cancel()
                }
            }

            if exclusionsChanged,
               !exclusions.excludedFolders.isEmpty
               || !exclusions.excludedFilenames.isEmpty
               || !exclusions.excludedKeywords.isEmpty {
                let matcher = ExclusionMatcher(rules: exclusions)
                for folderPath in bucketsByFolder.keys {
                    guard let bucket = bucketsByFolder[folderPath], !bucket.isEmpty else { continue }
                    bucketsByFolder[folderPath] = bucket.filtered(using: matcher)
                }
            }

            onUpdateWatch(cleanFolders.map(\.path), exclusions)
            publishNow()
            await persistSnapshotImmediately()
        }

        func rebuildIndex() async {
            guard !Task.isCancelled, !isShutDown else { return }

            if folders.isEmpty {
                let hadEntries = !bucketsByFolder.isEmpty
                bucketsByFolder.removeAll()
                lastAppliedVersionByFolder.removeAll()
                syncedFolderPaths.removeAll()
                syncedExclusions = exclusions
                if hadEntries {
                    contentVersion &+= 1
                    hasPendingSnapshotSave = true
                    publishNow()
                }
                if hadEntries || hasPendingSnapshotSave || !snapshotWriter.snapshotFileExists() {
                    await persistSnapshotImmediately()
                }
                return
            }

            let targetFolders = folders
            let minStartVersion = allocateVersion()
            let didMutateAny = await scanFoldersSingleFlight(
                targetFolders: targetFolders,
                minStartVersion: minStartVersion
            )

            guard !Task.isCancelled else { return }
            if didMutateAny || hasPendingSnapshotSave || !snapshotWriter.snapshotFileExists() {
                await persistSnapshotImmediately()
            }
        }

        func refreshFolder(rawPath: String) async {
            await refreshFolders(rawPaths: [rawPath])
        }

        func refreshFolders(rawPaths: Set<String>) async {
            guard !Task.isCancelled, !isShutDown else { return }

            let matchedFolders = resolveConfiguredFolders(for: rawPaths)
            guard !matchedFolders.isEmpty else { return }

            let minStartVersion = allocateVersion()
            let didMutateAny = await scanFoldersSingleFlight(
                targetFolders: matchedFolders,
                minStartVersion: minStartVersion
            )

            guard !Task.isCancelled else { return }
            if didMutateAny || hasPendingSnapshotSave || !snapshotWriter.snapshotFileExists() {
                await persistSnapshotImmediately()
            }
        }

        // MARK: - Coalesced FSEvents Processing

        func processFSEventsBatch(_ batch: FSEventsWatcher.ChangeBatch) async {
            guard !Task.isCancelled, !isShutDown, !batch.isEmpty else { return }

            var fullRescanTargets: [IndexedFolder] = []
            var fullRescanPaths: Set<String> = []

            for folder in resolveConfiguredFolders(for: batch.fullRescanRoots) {
                if fullRescanPaths.insert(folder.path).inserted {
                    fullRescanTargets.append(folder)
                }
            }

            var incrementalByFolderPath: [String: Set<String>] = [:]
            for (rawRoot, paths) in batch.changedPathsByRoot {
                guard !paths.isEmpty else { continue }
                let matched = resolveConfiguredFolders(for: [rawRoot])
                for folder in matched {
                    if fullRescanPaths.contains(folder.path) {
                        continue
                    }
                    if bucketsByFolder[folder.path] == nil {
                        // Folder has never been scanned yet; promote to full scan
                        if fullRescanPaths.insert(folder.path).inserted {
                            fullRescanTargets.append(folder)
                        }
                    } else {
                        var existing = incrementalByFolderPath[folder.path] ?? []
                        existing.formUnion(paths)
                        if existing.count > FSEventsWatcher.maxIncrementalPathsPerRoot {
                            incrementalByFolderPath.removeValue(forKey: folder.path)
                            if fullRescanPaths.insert(folder.path).inserted {
                                fullRescanTargets.append(folder)
                            }
                        } else {
                            incrementalByFolderPath[folder.path] = existing
                        }
                    }
                }
            }

            var didCommitAny = false

            if !fullRescanTargets.isEmpty {
                let minVersion = allocateVersion()
                if await scanFoldersSingleFlight(targetFolders: fullRescanTargets, minStartVersion: minVersion) {
                    didCommitAny = true
                }
            }

            for (folderPath, changedPaths) in incrementalByFolderPath {
                if Task.isCancelled || isShutDown { break }
                if await reconcileFolderIncremental(folderPath: folderPath, changedPaths: changedPaths) {
                    didCommitAny = true
                }
            }

            if didCommitAny && !isShutDown {
                scheduleDebouncedSnapshotSave()
            }
        }

        // MARK: - Single-Flight Per-Folder Scan

        private func scanFoldersSingleFlight(
            targetFolders: [IndexedFolder],
            minStartVersion: UInt64
        ) async -> Bool {
            guard !Task.isCancelled, !targetFolders.isEmpty else { return false }

            // Scan sequentially across folders to bound peak memory while preserving per-folder single-flight
            // and allowing concurrent refreshFolder calls on other folders to proceed without blocking.
            var anyCommitted = false
            for folder in targetFolders {
                if Task.isCancelled || isShutDown { break }
                if await ensureFullScan(
                    folderPath: folder.path,
                    requireStartAtOrAfter: minStartVersion
                ) {
                    anyCommitted = true
                }
            }
            return anyCommitted
        }

        private func ensureFullScan(
            folderPath: String,
            requireStartAtOrAfter minStartVersion: UInt64
        ) async -> Bool {
            while true {
                if Task.isCancelled || isShutDown { return false }
                guard folders.contains(where: { $0.path == folderPath }) else { return false }

                if var existing = inFlightWorkByFolder[folderPath] {
                    if existing.kind == .fullScan && existing.startedAtVersion >= minStartVersion {
                        existing.activeWaiters += 1
                        inFlightWorkByFolder[folderPath] = existing
                        return await awaitInFlightWork(
                            existing.task,
                            folderPath: folderPath,
                            workVersion: existing.startedAtVersion
                        )
                    } else {
                        // Wait for older work or incremental reconcile to finish before launching fresh scan
                        _ = await existing.task.value
                        continue
                    }
                }

                let scanVersion = allocateVersion()
                let capturedConfigVersion = configVersion
                let targetExclusions = exclusions
                let scanner = self.scanner

                let activeCount = (activeScanCountByFolder[folderPath] ?? 0) + 1
                activeScanCountByFolder[folderPath] = activeCount
                if activeCount > metrics.maxConcurrentScansPerFolder {
                    metrics.maxConcurrentScansPerFolder = activeCount
                }
                metrics.fullScanCount += 1

                let scanTask = Task<Bool, Never>(priority: .utility) { [weak self] in
                    let scannedBucket: CompactFolderIndex?
                    if Task.isCancelled {
                        scannedBucket = nil
                    } else {
                        let scanned = scanner.scanFolderCompact(folderPath, exclusions: targetExclusions)
                        scannedBucket = Task.isCancelled ? nil : scanned
                    }
                    guard let self else { return false }
                    return await self.finishFullScan(
                        folderPath: folderPath,
                        bucket: scannedBucket,
                        scanVersion: scanVersion,
                        expectedConfigVersion: capturedConfigVersion
                    )
                }

                inFlightWorkByFolder[folderPath] = InFlightFolderWork(
                    kind: .fullScan,
                    task: scanTask,
                    startedAtVersion: scanVersion,
                    activeWaiters: 1
                )

                return await awaitInFlightWork(
                    scanTask,
                    folderPath: folderPath,
                    workVersion: scanVersion
                )
            }
        }

        private func finishFullScan(
            folderPath: String,
            bucket: CompactFolderIndex?,
            scanVersion: UInt64,
            expectedConfigVersion: UInt64
        ) -> Bool {
            if let current = activeScanCountByFolder[folderPath] {
                if current <= 1 {
                    activeScanCountByFolder.removeValue(forKey: folderPath)
                } else {
                    activeScanCountByFolder[folderPath] = current - 1
                }
            }
            if inFlightWorkByFolder[folderPath]?.startedAtVersion == scanVersion {
                inFlightWorkByFolder.removeValue(forKey: folderPath)
            }

            guard !isShutDown,
                  let bucket,
                  expectedConfigVersion == configVersion,
                  folders.contains(where: { $0.path == folderPath }),
                  scanVersion > (lastAppliedVersionByFolder[folderPath] ?? 0) else {
                return false
            }

            let previousBucket = bucketsByFolder[folderPath]
            let didMutateContent: Bool
            if let previousBucket {
                didMutateContent = !previousBucket.contentEquals(bucket)
            } else {
                didMutateContent = true
            }

            lastAppliedVersionByFolder[folderPath] = scanVersion
            syncedFolderPaths.insert(folderPath)
            if syncedFolderPaths.isSuperset(of: folders.map(\.path)) {
                syncedExclusions = exclusions
            }

            if didMutateContent {
                bucketsByFolder[folderPath] = bucket
                contentVersion &+= 1
                hasPendingSnapshotSave = true
                publishNow()
            }
            return didMutateContent
        }

        // MARK: - Single-Flight Incremental Reconciliation

        private func reconcileFolderIncremental(
            folderPath: String,
            changedPaths: Set<String>
        ) async -> Bool {
            while true {
                if Task.isCancelled || isShutDown { return false }
                guard folders.contains(where: { $0.path == folderPath }) else { return false }

                if let existing = inFlightWorkByFolder[folderPath] {
                    _ = await existing.task.value
                    continue
                }

                guard let existingBucket = bucketsByFolder[folderPath] else {
                    return await ensureFullScan(
                        folderPath: folderPath,
                        requireStartAtOrAfter: allocateVersion()
                    )
                }

                let existingDirHiddenByPath = existingBucket.directoryHiddenStatus(forPaths: changedPaths)

                let reconcileVersion = allocateVersion()
                let capturedConfigVersion = configVersion
                let targetExclusions = exclusions
                let canonicalRoot = ExclusionMatcher.canonicalPath(folderPath)
                let scanner = self.scanner
                let snapshotOfExistingDirs = existingDirHiddenByPath

                metrics.incrementalReconcileCount += 1

                let reconcileTask = Task<Bool, Never>(priority: .utility) { [weak self] in
                    let delta = Self.computeIncrementalDelta(
                        changedPaths: changedPaths,
                        canonicalRoot: canonicalRoot,
                        exclusions: targetExclusions,
                        existingDirHiddenByPath: snapshotOfExistingDirs,
                        scanner: scanner
                    )
                    guard let self else { return false }
                    return await self.finishIncrementalReconcile(
                        folderPath: folderPath,
                        delta: delta,
                        reconcileVersion: reconcileVersion,
                        expectedConfigVersion: capturedConfigVersion
                    )
                }

                inFlightWorkByFolder[folderPath] = InFlightFolderWork(
                    kind: .incrementalReconcile,
                    task: reconcileTask,
                    startedAtVersion: reconcileVersion,
                    activeWaiters: 1
                )

                return await awaitInFlightWork(
                    reconcileTask,
                    folderPath: folderPath,
                    workVersion: reconcileVersion
                )
            }
        }

        private static func computeIncrementalDelta(
            changedPaths: Set<String>,
            canonicalRoot: String,
            exclusions: ExclusionRules,
            existingDirHiddenByPath: [String: Bool],
            scanner: DirectoryScanner
        ) -> IncrementalDelta? {
            guard !Task.isCancelled else { return nil }

            let matcher = ExclusionMatcher(rules: exclusions)
            let sortedPaths = changedPaths.sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count < rhs.count }
                return lhs < rhs
            }
            let rootPrefix = canonicalRoot == "/" ? "/" : (canonicalRoot + "/")

            var coveredDirPrefixes: [String] = []
            var delta = IncrementalDelta()
            var localPinyinCache: [String: PinyinConversionResult] = [:]

            for path in sortedPaths {
                if Task.isCancelled { return nil }
                guard path != canonicalRoot, path.hasPrefix(rootPrefix) else {
                    continue
                }
                if coveredDirPrefixes.contains(where: { path.hasPrefix($0) }) {
                    continue
                }

                var st = stat()
                if lstat(path, &st) != 0 {
                    delta.removedExact.insert(path)
                    let prefix = path + "/"
                    delta.removedPrefixes.append(prefix)
                    coveredDirPrefixes.append(prefix)
                    continue
                }

                let fileType = st.st_mode & S_IFMT
                let isSymbolicLink = (fileType == S_IFLNK)
                let isDirectory = (fileType == S_IFDIR) && !isSymbolicLink
                let parentHidden = scanner.isAncestorHidden(of: path, underCanonicalRoot: canonicalRoot)

                if !isDirectory {
                    if let entry = scanner.scanSingleEntry(
                        at: path,
                        underCanonicalRoot: canonicalRoot,
                        exclusions: matcher,
                        parentIsHidden: parentHidden,
                        pinyinCache: &localPinyinCache
                    ) {
                        delta.upsertedByPath[entry.path] = entry
                        if existingDirHiddenByPath[path] != nil {
                            let prefix = path + "/"
                            delta.removedPrefixes.append(prefix)
                            coveredDirPrefixes.append(prefix)
                        }
                    } else {
                        delta.removedExact.insert(path)
                        if existingDirHiddenByPath[path] != nil {
                            let prefix = path + "/"
                            delta.removedPrefixes.append(prefix)
                            coveredDirPrefixes.append(prefix)
                        }
                    }
                } else {
                    guard let dirEntry = scanner.scanSingleEntry(
                        at: path,
                        underCanonicalRoot: canonicalRoot,
                        exclusions: matcher,
                        parentIsHidden: parentHidden,
                        pinyinCache: &localPinyinCache
                    ) else {
                        delta.removedExact.insert(path)
                        let prefix = path + "/"
                        delta.removedPrefixes.append(prefix)
                        coveredDirPrefixes.append(prefix)
                        continue
                    }

                    if let previousHidden = existingDirHiddenByPath[path], previousHidden == dirEntry.isHidden {
                        delta.upsertedByPath[dirEntry.path] = dirEntry
                    } else {
                        let subtreeEntries = scanner.scanSubtree(
                            at: path,
                            underCanonicalRoot: canonicalRoot,
                            exclusions: matcher,
                            parentIsHidden: parentHidden,
                            pinyinCache: &localPinyinCache
                        )
                        if Task.isCancelled { return nil }
                        let prefix = path + "/"
                        delta.removedExact.insert(path)
                        delta.removedPrefixes.append(prefix)
                        coveredDirPrefixes.append(prefix)
                        for entry in subtreeEntries {
                            delta.upsertedByPath[entry.path] = entry
                        }
                    }
                }
            }

            return delta
        }

        private func finishIncrementalReconcile(
            folderPath: String,
            delta: IncrementalDelta?,
            reconcileVersion: UInt64,
            expectedConfigVersion: UInt64
        ) -> Bool {
            if inFlightWorkByFolder[folderPath]?.startedAtVersion == reconcileVersion {
                inFlightWorkByFolder.removeValue(forKey: folderPath)
            }

            guard !isShutDown,
                  let delta,
                  !delta.isEmpty,
                  expectedConfigVersion == configVersion,
                  folders.contains(where: { $0.path == folderPath }),
                  reconcileVersion > (lastAppliedVersionByFolder[folderPath] ?? 0),
                  var bucket = bucketsByFolder[folderPath] else {
                return false
            }

            let didMutate = bucket.applyIncrementalDelta(
                removedExact: delta.removedExact,
                removedPrefixes: delta.removedPrefixes,
                upsertedByPath: delta.upsertedByPath
            )
            guard didMutate else {
                return false
            }

            bucketsByFolder[folderPath] = bucket
            lastAppliedVersionByFolder[folderPath] = reconcileVersion
            contentVersion &+= 1
            hasPendingSnapshotSave = true
            publishNow()
            return true
        }

        private func awaitInFlightWork(
            _ task: Task<Bool, Never>,
            folderPath: String,
            workVersion: UInt64
        ) async -> Bool {
            await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                Task { [weak self] in
                    await self?.decrementWaiterAndCancelIfUnused(
                        folderPath: folderPath,
                        workVersion: workVersion
                    )
                }
            }
        }

        private func decrementWaiterAndCancelIfUnused(folderPath: String, workVersion: UInt64) {
            guard var work = inFlightWorkByFolder[folderPath],
                  work.startedAtVersion == workVersion else {
                return
            }
            work.activeWaiters = max(0, work.activeWaiters - 1)
            inFlightWorkByFolder[folderPath] = work
            if work.activeWaiters == 0 {
                work.task.cancel()
            }
        }

        private func resolveConfiguredFolders(for rawPaths: Set<String>) -> [IndexedFolder] {
            var matchedFolders: [IndexedFolder] = []
            var seenKeys: Set<String> = []

            for rawPath in rawPaths {
                let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let normalized = IndexedFolder.normalizePath(trimmed)
                let canonical = ExclusionMatcher.canonicalPath(normalized)

                if let matched = folders.first(where: {
                    $0.path == normalized || ExclusionMatcher.canonicalPath($0.path) == canonical
                }), seenKeys.insert(matched.path).inserted {
                    matchedFolders.append(matched)
                }
            }
            return matchedFolders
        }

        // MARK: - Helpers

        static func deduplicateFolders(_ folders: [IndexedFolder]) -> [IndexedFolder] {
            var seen: Set<String> = []
            var result: [IndexedFolder] = []
            result.reserveCapacity(folders.count)
            for folder in folders {
                let normalized = IndexedFolder.normalizePath(folder.path)
                guard !normalized.isEmpty else { continue }
                if seen.insert(normalized).inserted {
                    var normalizedFolder = folder
                    normalizedFolder.path = normalized
                    result.append(normalizedFolder)
                }
            }
            return result
        }

        static func hasOverlappingFolders(_ orderedFolders: [IndexedFolder]) -> Bool {
            guard orderedFolders.count > 1 else { return false }
            let canonicals = orderedFolders.map { ExclusionMatcher.canonicalPath($0.path) }
            for i in 0..<canonicals.count {
                let a = canonicals[i]
                for j in (i + 1)..<canonicals.count {
                    let b = canonicals[j]
                    if a == b || a == "/" || b == "/" || b.hasPrefix(a + "/") || a.hasPrefix(b + "/") {
                        return true
                    }
                }
            }
            return false
        }

        static func publishBuckets(
            _ buckets: [String: CompactFolderIndex],
            orderedFolders: [IndexedFolder],
            foldersOverlap: Bool? = nil
        ) -> (buckets: [CompactFolderIndex], totalCount: Int) {
            if orderedFolders.isEmpty {
                return ([], 0)
            }
            if orderedFolders.count == 1 {
                if let bucket = buckets[orderedFolders[0].path], !bucket.isEmpty {
                    return ([bucket], bucket.liveCount)
                }
                return ([], 0)
            }

            let overlap = foldersOverlap ?? hasOverlappingFolders(orderedFolders)
            if !overlap {
                var published: [CompactFolderIndex] = []
                published.reserveCapacity(orderedFolders.count)
                var totalCount = 0
                for folder in orderedFolders {
                    if let bucket = buckets[folder.path], !bucket.isEmpty {
                        published.append(bucket)
                        totalCount += bucket.liveCount
                    }
                }
                return (published, totalCount)
            }

            // Overlapping folders: deduplicate in orderedFolders precedence using tombstones on shared Bases
            // so original per-folder buckets remain intact when a parent folder is later removed.
            var seenPaths: Set<String> = []
            var published: [CompactFolderIndex] = []
            published.reserveCapacity(orderedFolders.count)
            var totalCount = 0

            for folder in orderedFolders {
                guard var bucket = buckets[folder.path], !bucket.isEmpty else { continue }
                let base = bucket.base
                let hasDeletions = !bucket.deletedBaseIndices.isEmpty

                for idx in 0..<base.records.count {
                    if hasDeletions && bucket.deletedBaseIndices.contains(idx) {
                        continue
                    }
                    let path = base.materializePath(at: idx)
                    if !seenPaths.insert(path).inserted {
                        bucket.deletedBaseIndices.insert(idx)
                    }
                }

                if !bucket.upsertedByPath.isEmpty {
                    var duplicateOverlayKeys: [String] = []
                    for (path, _) in bucket.upsertedByPath {
                        if !seenPaths.insert(path).inserted {
                            duplicateOverlayKeys.append(path)
                        }
                    }
                    for key in duplicateOverlayKeys {
                        bucket.upsertedByPath.removeValue(forKey: key)
                    }
                }

                if !bucket.isEmpty {
                    published.append(bucket)
                    totalCount += bucket.liveCount
                }
            }

            return (published, totalCount)
        }
    }

    private final class EngineRefBox: @unchecked Sendable {
        weak var engine: FileIndexEngine?
    }

    private let readLock: OSAllocatedUnfairLock<ReadState>
    private let pendingFSEventsLock = OSAllocatedUnfairLock(initialState: PendingFSEventsState())
    private let scorer = SearchScorer()
    private let contentScanner = ContentScanner()
    private let frecencyStore: (any FrecencyStoring)?
    private let watcher: FSEventsWatcher
    private let coordinator: Coordinator

    public convenience init(
        snapshotURL: URL? = nil,
        frecencyStore: (any FrecencyStoring)? = JSONFrecencyStore()
    ) {
        self.init(
            snapshotURL: snapshotURL,
            frecencyStore: frecencyStore,
            snapshotSaveDebounceSeconds: 300.0
        )
    }

    init(
        snapshotURL: URL? = nil,
        frecencyStore: (any FrecencyStoring)? = JSONFrecencyStore(),
        snapshotSaveDebounceSeconds: TimeInterval
    ) {
        self.frecencyStore = frecencyStore
        let snapshotStore = IndexSnapshotStore(snapshotURL: snapshotURL)
        let snapshotWriter = SnapshotWriteCoordinator(store: snapshotStore)
        let ignoredPaths = Self.buildIgnoredPaths(snapshotURL: snapshotStore.fileURL)
        let scanner = DirectoryScanner()
        let loaded = try? snapshotStore.loadCompact()

        let initialFolders = Coordinator.deduplicateFolders(loaded?.folders ?? [])
        let initialExclusions = loaded?.exclusions ?? ExclusionRules()
        let validFolderPaths = Set(initialFolders.map(\.path))
        let initialBuckets = (loaded?.bucketsByFolder ?? [:]).filter { validFolderPaths.contains($0.key) }
        let published = Coordinator.publishBuckets(initialBuckets, orderedFolders: initialFolders)

        let readLock = OSAllocatedUnfairLock(
            initialState: ReadState(buckets: published.buckets, totalCount: published.totalCount)
        )
        self.readLock = readLock

        let engineBox = EngineRefBox()
        let createdWatcher = FSEventsWatcher(batchDebounceInterval: 0.35) { batch in
            engineBox.engine?.enqueueFSEventsBatch(batch)
        }
        self.watcher = createdWatcher

        self.coordinator = Coordinator(
            folders: initialFolders,
            exclusions: initialExclusions,
            bucketsByFolder: initialBuckets,
            didLoadSnapshot: loaded != nil,
            scanner: scanner,
            snapshotWriter: snapshotWriter,
            snapshotSaveDebounceSeconds: snapshotSaveDebounceSeconds,
            onPublish: { buckets, totalCount in
                readLock.withLock { state in
                    state.buckets = buckets
                    state.totalCount = totalCount
                }
            },
            onUpdateWatch: { paths, exclusions in
                createdWatcher.updateConfiguration(
                    watchedPaths: paths,
                    exclusions: exclusions,
                    ignoredPaths: ignoredPaths
                )
            }
        )

        engineBox.engine = self

        if !initialFolders.isEmpty {
            createdWatcher.updateConfiguration(
                watchedPaths: initialFolders.map(\.path),
                exclusions: initialExclusions,
                ignoredPaths: ignoredPaths
            )
        }
    }

    deinit {
        watcher.stop()
        let drainTask: Task<Void, Never>? = pendingFSEventsLock.withLock { state in
            state.isStopped = true
            state.batch = FSEventsWatcher.ChangeBatch()
            let task = state.drainTask
            state.drainTask = nil
            return task
        }
        drainTask?.cancel()
        let coord = coordinator
        Task(priority: .utility) {
            await coord.shutdown()
        }
    }

    public func updateConfiguration(folders: [IndexedFolder], exclusions: ExclusionRules) async {
        await coordinator.updateConfiguration(folders: folders, exclusions: exclusions)
    }

    public func rebuildIndex() async {
        await coordinator.rebuildIndex()
    }

    public func refreshFolder(_ folder: IndexedFolder) async {
        await coordinator.refreshFolder(rawPath: folder.path)
    }

    public func refreshFolder(_ folderPath: String) async {
        await coordinator.refreshFolder(rawPath: folderPath)
    }

    public func hasMatchingSnapshot(
        for folders: [IndexedFolder],
        exclusions: ExclusionRules
    ) async -> Bool {
        await coordinator.hasMatchingSnapshot(for: folders, exclusions: exclusions)
    }

    public func flushPendingSnapshot() async {
        await coordinator.flushPendingSnapshot()
    }

    public func flushPendingSnapshotSync(timeout: TimeInterval = 3.0) {
        let semaphore = DispatchSemaphore(value: 0)
        let coord = coordinator
        Task.detached(priority: .userInitiated) {
            await coord.flushPendingSnapshot()
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + max(0.1, timeout))
    }

    public func search(_ query: SearchQuery) async -> [SearchResult] {
        let frecencyBonuses = frecencyStore?.bonusSnapshot() ?? [:]
        if PathBrowser.isPathQuery(query.rawText) {
            return PathBrowser.browse(query: query, frecencyBonuses: frecencyBonuses).results
        }
        let buckets = readLock.withLock { $0.buckets }
        return scorer.score(compactBuckets: buckets, query: query, frecencyBonuses: frecencyBonuses)
    }

    public func browsePath(_ query: SearchQuery) async -> PathBrowseResponse? {
        guard PathBrowser.isPathQuery(query.rawText) else { return nil }
        let frecencyBonuses = frecencyStore?.bonusSnapshot() ?? [:]
        return PathBrowser.browse(query: query, frecencyBonuses: frecencyBonuses)
    }

    public func searchContent(_ query: SearchQuery) async -> [SearchResult] {
        guard !Task.isCancelled, query.maxResults > 0, query.kindFilter != .folders else { return [] }

        let components = SearchScorer.parseQueryComponents(query)
        guard !components.rawTerms.isEmpty else { return [] }

        let allowedExtMatcher = UTF8ExtensionSet(components.allowedExtensions)
        let hasExtFilter = !allowedExtMatcher.isEmpty
        let includeHidden = query.includeHidden

        let buckets = readLock.withLock { $0.buckets }
        var candidates: [FileEntry] = []
        for bucket in buckets {
            let base = bucket.base
            let records = base.records
            let deleted = bucket.deletedBaseIndices
            let hasDeletions = !deleted.isEmpty

            for idx in 0..<records.count {
                if hasDeletions && deleted.contains(idx) {
                    continue
                }
                let rec = records[idx]
                if rec.isDirectory || rec.isDataless || (!includeHidden && rec.isHidden) {
                    continue
                }
                if rec.hasCustomOverride, let custom = base.customOverrides[idx] {
                    if (!hasExtFilter || components.allowedExtensions.contains(custom.extLower))
                        && SupportedContentTypes.category(for: custom) != nil {
                        candidates.append(custom)
                    }
                    continue
                }
                if rec.extLen == 0 {
                    continue
                }
                let matchesExt = base.withExtLowerBytes(record: rec) { extBuf -> Bool in
                    if hasExtFilter && !allowedExtMatcher.contains(extBuf) {
                        return false
                    }
                    return SupportedContentTypes.isSupportedLowercasedUTF8(extBuf)
                }
                if matchesExt {
                    candidates.append(base.materializeEntry(at: idx))
                }
            }

            if !bucket.upsertedByPath.isEmpty {
                for entry in bucket.upsertedByPath.values {
                    if !entry.isDirectory
                        && !entry.isDataless
                        && (includeHidden || !entry.isHidden)
                        && (!hasExtFilter || components.allowedExtensions.contains(entry.extLower))
                        && SupportedContentTypes.category(for: entry) != nil {
                        candidates.append(entry)
                    }
                }
            }
        }

        guard !candidates.isEmpty, !Task.isCancelled else { return [] }

        var results = await contentScanner.scan(
            entries: candidates,
            query: components.rawTerms.joined(separator: " "),
            maxResults: query.maxResults,
            sortMode: query.sortMode,
            foldersOnTop: query.foldersOnTop
        )

        if let frecencyStore, !results.isEmpty {
            let bonuses = frecencyStore.bonusSnapshot()
            if !bonuses.isEmpty {
                var didAdjust = false
                for idx in results.indices {
                    let result = results[idx]
                    if let bonus = bonuses[result.entry.path], bonus > 0 {
                        results[idx] = SearchResult(
                            id: result.id,
                            entry: result.entry,
                            score: result.score + bonus,
                            matchedSnippet: result.matchedSnippet,
                            matchKind: result.matchKind,
                            contentSnippet: result.contentSnippet
                        )
                        didAdjust = true
                    }
                }
                if didAdjust {
                    results.sort { lhs, rhs in
                        SearchScorer.compareResults(
                            lhs,
                            rhs,
                            sortMode: query.sortMode,
                            foldersOnTop: query.foldersOnTop
                        )
                    }
                }
            }
        }

        return results
    }

    public func entryCount() async -> Int {
        readLock.withLock { $0.totalCount }
    }

    public func recordFileOpen(path: String) async {
        let canonical = ExclusionMatcher.canonicalPath(path)
        frecencyStore?.recordOpen(path: canonical)
    }

    func debugMetrics() async -> DebugMetrics {
        await coordinator.debugMetrics()
    }

    // MARK: - Private FSEvents Drain

    private func enqueueFSEventsBatch(_ batch: FSEventsWatcher.ChangeBatch) {
        guard !batch.isEmpty else { return }

        pendingFSEventsLock.withLock { state in
            guard !state.isStopped else { return }
            state.batch.merge(batch)
            guard state.drainTask == nil else { return }

            state.drainTask = Task(priority: .utility) { [weak self] in
                await self?.drainFSEventsLoop()
            }
        }
    }

    private func drainFSEventsLoop() async {
        while !Task.isCancelled {
            let nextBatch: FSEventsWatcher.ChangeBatch? = pendingFSEventsLock.withLock { state in
                if state.isStopped || state.batch.isEmpty {
                    state.drainTask = nil
                    return nil
                }
                let taken = state.batch
                state.batch = FSEventsWatcher.ChangeBatch()
                return taken
            }

            guard let nextBatch else { break }
            await coordinator.processFSEventsBatch(nextBatch)
        }
    }

    private static func buildIgnoredPaths(snapshotURL: URL) -> [String] {
        var paths: Set<String> = []
        let snapshotPath = IndexedFolder.normalizePath(snapshotURL.path)
        if !snapshotPath.isEmpty {
            paths.insert(snapshotPath)
        }

        let defaultAppSupportDir = IndexedFolder.normalizePath(
            AppSupportPaths.defaultFileURL(filename: "index-snapshot.json")
                .deletingLastPathComponent()
                .path
        )
        if !defaultAppSupportDir.isEmpty {
            let snapshotDir = IndexedFolder.normalizePath(snapshotURL.deletingLastPathComponent().path)
            if snapshotDir == defaultAppSupportDir || snapshotDir.hasPrefix(defaultAppSupportDir + "/") {
                paths.insert(defaultAppSupportDir)
            }
        }

        let defaultSettings = IndexedFolder.normalizePath(JSONSettingsStore.defaultFileURL().path)
        if !defaultSettings.isEmpty {
            paths.insert(defaultSettings)
        }
        let defaultFrecency = IndexedFolder.normalizePath(JSONFrecencyStore.defaultFileURL().path)
        if !defaultFrecency.isEmpty {
            paths.insert(defaultFrecency)
        }
        if let envSettings = AppSupportPaths.environmentOverrideURL(forKey: JSONSettingsStore.environmentPathKey) {
            let normalized = IndexedFolder.normalizePath(envSettings.path)
            if !normalized.isEmpty {
                paths.insert(normalized)
            }
        }
        if let envFrecency = AppSupportPaths.environmentOverrideURL(forKey: JSONFrecencyStore.environmentPathKey) {
            let normalized = IndexedFolder.normalizePath(envFrecency.path)
            if !normalized.isEmpty {
                paths.insert(normalized)
            }
        }
        return Array(paths)
    }
}
