import CoreGraphics
import Foundation
import ImageIO

/// MainActor-isolated synchronous LRU cache for already-decoded exercise
/// thumbnails so `ExerciseThumbnailView` renders cached illustrations on the
/// very first frame without a 1-frame fallback flicker during scrolling.
@MainActor
final class ExerciseThumbnailMemoryCache {
    static let shared = ExerciseThumbnailMemoryCache()

    private let maxEntries: Int
    private var storage: [String: CGImage] = [:]
    private var accessOrder: [String] = []

    init(maxEntries: Int = 160) {
        self.maxEntries = max(1, maxEntries)
    }

    func image(for mediaKey: String) -> CGImage? {
        let trimmedKey = mediaKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty, let cached = storage[trimmedKey] else {
            return nil
        }
        touchLRU(trimmedKey)
        return cached
    }

    func store(_ image: CGImage, for mediaKey: String) {
        let trimmedKey = mediaKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return }
        storage[trimmedKey] = image
        touchLRU(trimmedKey)
        while accessOrder.count > maxEntries {
            let evicted = accessOrder.removeFirst()
            storage.removeValue(forKey: evicted)
        }
    }

    func clear() {
        storage.removeAll()
        accessOrder.removeAll()
    }

    private func touchLRU(_ key: String) {
        if let index = accessOrder.firstIndex(of: key) {
            accessOrder.remove(at: index)
        }
        accessOrder.append(key)
    }
}

/// Single decoded animation frame and its display duration in seconds.
struct ExerciseAnimationFrame: Sendable {
    let image: CGImage
    let duration: TimeInterval
}

/// Pure value-type state machine driving exercise detail animation playback,
/// `Reduce Motion` static degradation, tap-to-pause toggling, and clean memory
/// release on dismiss.
struct ExerciseAnimationPlaybackState: Sendable {
    static let minimumFrameDuration: TimeInterval = 0.06
    static let maximumFrameDuration: TimeInterval = 2.0
    static let defaultFrameDuration: TimeInterval = 0.12

    private(set) var mediaKey: String?
    private(set) var frames: [ExerciseAnimationFrame] = []
    private(set) var currentFrameIndex: Int = 0
    private(set) var isUserPaused: Bool = false
    private(set) var reduceMotion: Bool = false

    var hasAnimation: Bool {
        frames.count >= 2
    }

    var canTogglePlayback: Bool {
        hasAnimation && !reduceMotion
    }

    var isAnimating: Bool {
        canTogglePlayback && !isUserPaused
    }

    var displayedFrameImage: CGImage? {
        guard hasAnimation, !reduceMotion, frames.indices.contains(currentFrameIndex) else {
            return nil
        }
        return frames[currentFrameIndex].image
    }

    var currentFrameDelayNanoseconds: UInt64 {
        let rawDuration: TimeInterval = if frames.indices.contains(currentFrameIndex) {
            frames[currentFrameIndex].duration
        } else {
            Self.defaultFrameDuration
        }
        let clamped = min(Self.maximumFrameDuration, max(Self.minimumFrameDuration, rawDuration))
        return UInt64((clamped * 1_000_000_000).rounded())
    }

    mutating func load(
        mediaKey: String,
        frames: [ExerciseAnimationFrame],
        reduceMotion: Bool
    ) {
        let trimmed = mediaKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.mediaKey = trimmed.isEmpty ? nil : trimmed
        self.reduceMotion = reduceMotion
        self.currentFrameIndex = 0
        self.isUserPaused = false
        if reduceMotion || frames.count < 2 || trimmed.isEmpty {
            self.frames = []
        } else {
            self.frames = frames
        }
    }

    mutating func setReduceMotion(_ reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        if reduceMotion {
            currentFrameIndex = 0
            isUserPaused = false
            frames.removeAll()
        }
    }

    mutating func advanceFrame() {
        guard isAnimating else { return }
        currentFrameIndex = (currentFrameIndex + 1) % frames.count
    }

    mutating func togglePause() {
        guard canTogglePlayback else { return }
        isUserPaused.toggle()
    }

    mutating func reset() {
        mediaKey = nil
        frames.removeAll()
        currentFrameIndex = 0
        isUserPaused = false
    }
}

/// Asynchronous ImageIO animated WebP loader for the exercise detail sheet.
/// Coalesces concurrent in-flight requests per `mediaKey` without permanently
/// retaining multi-frame `CGImage` sequences after the detail sheet closes, and
/// cancels the underlying decode task immediately once all awaiting callers cancel.
actor ExerciseAnimatedThumbnailLoader {
    typealias FrameDecodeHook = @Sendable (_ frameIndex: Int, _ totalFrames: Int) async -> Void

    private struct InFlightEntry {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<[ExerciseAnimationFrame], Never>]
    }

    static let shared = ExerciseAnimatedThumbnailLoader()
    static let animatedMediaDirectoryName = "ExerciseMediaAnimated"
    static let animatedMediaFileExtension = "webp"

    private let frameDecodeHook: FrameDecodeHook?
    private var inFlight: [URL: InFlightEntry] = [:]
    private var runningDecodeIDs: Set<UUID> = []
    private var idleContinuations: [UUID: CheckedContinuation<Void, Never>] = [:]

    init(frameDecodeHook: FrameDecodeHook? = nil) {
        self.frameDecodeHook = frameDecodeHook
    }

    func inFlightCount() -> Int {
        inFlight.count
    }

    func waiterCount(for mediaKey: String, bundle: Bundle = .main) -> Int {
        guard let url = Self.resourceURL(for: mediaKey, bundle: bundle) else { return 0 }
        return inFlight[url]?.waiters.count ?? 0
    }

    func waitUntilAllDecodeTasksFinish() async {
        if runningDecodeIDs.isEmpty {
            return
        }
        let waiterID = UUID()
        await withCheckedContinuation { continuation in
            if runningDecodeIDs.isEmpty {
                continuation.resume()
            } else {
                idleContinuations[waiterID] = continuation
            }
        }
    }

    func frames(
        for mediaKey: String,
        bundle: Bundle = .main
    ) async -> [ExerciseAnimationFrame] {
        guard !Task.isCancelled else { return [] }
        let trimmedKey = mediaKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return [] }

        guard let url = Self.resourceURL(for: trimmedKey, bundle: bundle) else {
            return []
        }

        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                registerWaiter(
                    waiterID,
                    for: url,
                    isAlreadyCancelled: Task.isCancelled,
                    continuation: continuation
                )
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(waiterID, for: url)
            }
        }
    }

    private func registerWaiter(
        _ waiterID: UUID,
        for url: URL,
        isAlreadyCancelled: Bool,
        continuation: CheckedContinuation<[ExerciseAnimationFrame], Never>
    ) {
        guard !isAlreadyCancelled else {
            continuation.resume(returning: [])
            return
        }

        if var existing = inFlight[url], !existing.task.isCancelled {
            existing.waiters[waiterID] = continuation
            inFlight[url] = existing
            return
        }

        let entryID = UUID()
        let hook = frameDecodeHook
        runningDecodeIDs.insert(entryID)
        let decodeTask = Task.detached(priority: .userInitiated) { [weak self] in
            let decoded = await Self.decodeFramesAsync(at: url, frameDecodeHook: hook)
            await self?.completeEntry(for: url, entryID: entryID, frames: decoded)
        }
        inFlight[url] = InFlightEntry(
            id: entryID,
            task: decodeTask,
            waiters: [waiterID: continuation]
        )
    }

    private func cancelWaiter(_ waiterID: UUID, for url: URL) {
        guard var entry = inFlight[url],
              let continuation = entry.waiters.removeValue(forKey: waiterID) else {
            return
        }
        if entry.waiters.isEmpty {
            entry.task.cancel()
            inFlight.removeValue(forKey: url)
        } else {
            inFlight[url] = entry
        }
        continuation.resume(returning: [])
    }

    private func completeEntry(
        for url: URL,
        entryID: UUID,
        frames: [ExerciseAnimationFrame]
    ) {
        runningDecodeIDs.remove(entryID)
        if runningDecodeIDs.isEmpty && !idleContinuations.isEmpty {
            let pending = Array(idleContinuations.values)
            idleContinuations.removeAll()
            for continuation in pending {
                continuation.resume()
            }
        }
        guard let entry = inFlight[url], entry.id == entryID else { return }
        inFlight.removeValue(forKey: url)
        let payload = entry.task.isCancelled ? [] : frames
        for continuation in entry.waiters.values {
            continuation.resume(returning: payload)
        }
    }

    nonisolated static func resourceURL(
        for mediaKey: String,
        bundle: Bundle = .main
    ) -> URL? {
        let trimmedKey = mediaKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return nil }
        return bundle.url(
            forResource: trimmedKey,
            withExtension: animatedMediaFileExtension,
            subdirectory: animatedMediaDirectoryName
        )
    }

    private nonisolated static func decodeFramesAsync(
        at url: URL,
        frameDecodeHook: FrameDecodeHook?
    ) async -> [ExerciseAnimationFrame] {
        guard !Task.isCancelled,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return []
        }
        return await decodeFramesAsync(from: source, frameDecodeHook: frameDecodeHook)
    }

    nonisolated static func decodeFrames(at url: URL) -> [ExerciseAnimationFrame] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return []
        }
        return decodeFrames(from: source)
    }

    nonisolated static func decodeFrames(from data: Data) -> [ExerciseAnimationFrame] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return []
        }
        return decodeFrames(from: source)
    }

    private nonisolated static func decodeFramesAsync(
        from source: CGImageSource,
        frameDecodeHook: FrameDecodeHook?
    ) async -> [ExerciseAnimationFrame] {
        guard !Task.isCancelled else { return [] }
        let count = CGImageSourceGetCount(source)
        guard count >= 2 else { return [] }

        let imageOptions: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: false,
        ]
        var frames: [ExerciseAnimationFrame] = []
        frames.reserveCapacity(count)

        for index in 0..<count {
            if Task.isCancelled {
                frames.removeAll()
                return []
            }
            if let frameDecodeHook {
                await frameDecodeHook(index, count)
                if Task.isCancelled {
                    frames.removeAll()
                    return []
                }
            }
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, index, imageOptions as CFDictionary) else {
                continue
            }
            if Task.isCancelled {
                frames.removeAll()
                return []
            }
            let delay = frameDelay(source: source, index: index)
            frames.append(ExerciseAnimationFrame(image: cgImage, duration: delay))
        }

        return frames.count >= 2 ? frames : []
    }

    private nonisolated static func decodeFrames(from source: CGImageSource) -> [ExerciseAnimationFrame] {
        guard !Task.isCancelled else { return [] }
        let count = CGImageSourceGetCount(source)
        guard count >= 2 else { return [] }

        let imageOptions: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: false,
        ]
        var frames: [ExerciseAnimationFrame] = []
        frames.reserveCapacity(count)

        for index in 0..<count {
            if Task.isCancelled {
                frames.removeAll()
                return []
            }
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, index, imageOptions as CFDictionary) else {
                continue
            }
            if Task.isCancelled {
                frames.removeAll()
                return []
            }
            let delay = frameDelay(source: source, index: index)
            frames.append(ExerciseAnimationFrame(image: cgImage, duration: delay))
        }

        return frames.count >= 2 ? frames : []
    }

    private nonisolated static func frameDelay(source: CGImageSource, index: Int) -> TimeInterval {
        guard let rawProps = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else {
            return ExerciseAnimationPlaybackState.defaultFrameDuration
        }

        if let webpDict = rawProps[kCGImagePropertyWebPDictionary] as? [CFString: Any] {
            if let unclamped = webpDict[kCGImagePropertyWebPUnclampedDelayTime] as? Double, unclamped > 0.01 {
                return min(
                    ExerciseAnimationPlaybackState.maximumFrameDuration,
                    max(ExerciseAnimationPlaybackState.minimumFrameDuration, unclamped)
                )
            }
            if let clamped = webpDict[kCGImagePropertyWebPDelayTime] as? Double, clamped > 0.01 {
                return min(
                    ExerciseAnimationPlaybackState.maximumFrameDuration,
                    max(ExerciseAnimationPlaybackState.minimumFrameDuration, clamped)
                )
            }
        }

        if let gifDict = rawProps[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
            if let unclamped = gifDict[kCGImagePropertyGIFUnclampedDelayTime] as? Double, unclamped > 0.01 {
                return min(
                    ExerciseAnimationPlaybackState.maximumFrameDuration,
                    max(ExerciseAnimationPlaybackState.minimumFrameDuration, unclamped)
                )
            }
            if let clamped = gifDict[kCGImagePropertyGIFDelayTime] as? Double, clamped > 0.01 {
                return min(
                    ExerciseAnimationPlaybackState.maximumFrameDuration,
                    max(ExerciseAnimationPlaybackState.minimumFrameDuration, clamped)
                )
            }
        }

        return ExerciseAnimationPlaybackState.defaultFrameDuration
    }
}

/// Cross-platform asynchronous HEIC thumbnail loader backed by `ImageIO`
/// and a bounded in-memory LRU cache. Returns `CGImage` (natively `Sendable`
/// in Swift 6) so both iOS and macOS views share one decode pipeline without
/// main-thread disk I/O. Populates a synchronous `@MainActor` fast-path cache
/// upon decode so scrolling views hit memory synchronously without flicker.
actor ExerciseThumbnailLoader {
    static let shared = ExerciseThumbnailLoader()
    static let mediaDirectoryName = "ExerciseMedia"
    static let mediaFileExtension = "heic"

    private let maxCachedEntries: Int
    private let syncCache: ExerciseThumbnailMemoryCache?
    private var cache: [String: CGImage] = [:]
    private var accessOrder: [String] = []
    private var inFlight: [String: Task<CGImage?, Never>] = [:]

    init(
        maxCachedEntries: Int = 160,
        syncCache: ExerciseThumbnailMemoryCache? = nil
    ) {
        self.maxCachedEntries = max(1, maxCachedEntries)
        self.syncCache = syncCache
    }

    @MainActor
    static func synchronousCachedImage(
        for mediaKey: String?,
        cache: ExerciseThumbnailMemoryCache = .shared
    ) -> CGImage? {
        guard let mediaKey else { return nil }
        return cache.image(for: mediaKey)
    }

    /// Synchronously resolves a single static `.heic` thumbnail on `@MainActor`
    /// for the 180pt detail sheet: returns an existing LRU memory hit or decodes
    /// the ~4 KB bundled `.heic` on demand and populates `cache` so the very first
    /// render pass shows the static illustration with zero placeholder flash.
    @MainActor
    static func synchronousOrDecodedImage(
        for mediaKey: String?,
        bundle: Bundle = .main,
        cache: ExerciseThumbnailMemoryCache = .shared
    ) -> CGImage? {
        guard let mediaKey else { return nil }
        let trimmedKey = mediaKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return nil }
        if let cached = cache.image(for: trimmedKey) {
            return cached
        }
        guard let url = resourceURL(for: trimmedKey, bundle: bundle),
              let decoded = decodeCGImage(at: url) else {
            return nil
        }
        cache.store(decoded, for: trimmedKey)
        return decoded
    }

    @MainActor
    static func seedSynchronousCache(
        _ image: CGImage,
        for mediaKey: String,
        cache: ExerciseThumbnailMemoryCache = .shared
    ) {
        cache.store(image, for: mediaKey)
    }

    func image(
        for mediaKey: String,
        bundle: Bundle = .main
    ) async -> CGImage? {
        let trimmedKey = mediaKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return nil }

        if let cached = cache[trimmedKey] {
            touchLRU(trimmedKey)
            await publishToSyncCache(cached, for: trimmedKey)
            return cached
        }

        if let existingTask = inFlight[trimmedKey] {
            return await existingTask.value
        }

        guard let url = Self.resourceURL(for: trimmedKey, bundle: bundle) else {
            return nil
        }

        let decodeTask = Task.detached(priority: .userInitiated) { () -> CGImage? in
            Self.decodeCGImage(at: url)
        }
        inFlight[trimmedKey] = decodeTask
        let decoded = await decodeTask.value
        inFlight.removeValue(forKey: trimmedKey)

        if let decoded {
            storeInCache(decoded, for: trimmedKey)
            await publishToSyncCache(decoded, for: trimmedKey)
        }
        return decoded
    }

    func cachedImage(for mediaKey: String) async -> CGImage? {
        let trimmedKey = mediaKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty, let cached = cache[trimmedKey] else {
            return nil
        }
        touchLRU(trimmedKey)
        await publishToSyncCache(cached, for: trimmedKey)
        return cached
    }

    func clearCache() {
        cache.removeAll()
        accessOrder.removeAll()
        let targetCache = syncCache
        let isSharedInstance = self === Self.shared
        Task { @MainActor in
            if let targetCache {
                targetCache.clear()
            } else if isSharedInstance {
                ExerciseThumbnailMemoryCache.shared.clear()
            }
        }
    }

    private func publishToSyncCache(_ image: CGImage, for key: String) async {
        let targetCache = syncCache
        let isSharedInstance = self === Self.shared
        await MainActor.run {
            if let targetCache {
                targetCache.store(image, for: key)
            } else if isSharedInstance {
                ExerciseThumbnailMemoryCache.shared.store(image, for: key)
            }
        }
    }

    nonisolated static func resourceURL(
        for mediaKey: String,
        bundle: Bundle = .main
    ) -> URL? {
        bundle.url(
            forResource: mediaKey,
            withExtension: mediaFileExtension,
            subdirectory: mediaDirectoryName
        )
    }

    private nonisolated static func decodeCGImage(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: true,
        ]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }

    private func storeInCache(_ image: CGImage, for key: String) {
        cache[key] = image
        touchLRU(key)
        while accessOrder.count > maxCachedEntries {
            let evicted = accessOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }

    private func touchLRU(_ key: String) {
        if let index = accessOrder.firstIndex(of: key) {
            accessOrder.remove(at: index)
        }
        accessOrder.append(key)
    }
}
