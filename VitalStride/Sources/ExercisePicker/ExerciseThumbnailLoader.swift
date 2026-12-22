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
