import CoreGraphics
import Foundation
import ImageIO

/// Cross-platform asynchronous HEIC thumbnail loader backed by `ImageIO`
/// and a bounded in-memory LRU cache. Returns `CGImage` (natively `Sendable`
/// in Swift 6) so both iOS and macOS views share one decode pipeline without
/// main-thread disk I/O.
actor ExerciseThumbnailLoader {
    static let shared = ExerciseThumbnailLoader()
    static let mediaDirectoryName = "ExerciseMedia"
    static let mediaFileExtension = "heic"

    private let maxCachedEntries: Int
    private var cache: [String: CGImage] = [:]
    private var accessOrder: [String] = []
    private var inFlight: [String: Task<CGImage?, Never>] = [:]

    init(maxCachedEntries: Int = 160) {
        self.maxCachedEntries = max(1, maxCachedEntries)
    }

    func image(
        for mediaKey: String,
        bundle: Bundle = .main
    ) async -> CGImage? {
        let trimmedKey = mediaKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return nil }

        if let cached = cache[trimmedKey] {
            touchLRU(trimmedKey)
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
        }
        return decoded
    }

    func cachedImage(for mediaKey: String) -> CGImage? {
        cache[mediaKey]
    }

    func clearCache() {
        cache.removeAll()
        accessOrder.removeAll()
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
