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
/// retaining multi-frame `CGImage` sequences after the detail sheet closes.
actor ExerciseAnimatedThumbnailLoader {
    static let shared = ExerciseAnimatedThumbnailLoader()
    static let animatedMediaDirectoryName = "ExerciseMediaAnimated"
    static let animatedMediaFileExtension = "webp"

    private var inFlight: [String: Task<[ExerciseAnimationFrame], Never>] = [:]

    func frames(
        for mediaKey: String,
        bundle: Bundle = .main
    ) async -> [ExerciseAnimationFrame] {
        let trimmedKey = mediaKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return [] }

        if let existingTask = inFlight[trimmedKey] {
            return await existingTask.value
        }

        guard let url = Self.resourceURL(for: trimmedKey, bundle: bundle) else {
            return []
        }

        let decodeTask = Task.detached(priority: .userInitiated) { () -> [ExerciseAnimationFrame] in
            Self.decodeFrames(at: url)
        }
        inFlight[trimmedKey] = decodeTask
        let decoded = await decodeTask.value
        inFlight.removeValue(forKey: trimmedKey)
        return decoded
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

    private nonisolated static func decodeFrames(from source: CGImageSource) -> [ExerciseAnimationFrame] {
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
                return []
            }
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, index, imageOptions as CFDictionary) else {
                continue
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
