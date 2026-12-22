import Foundation
import Testing
@testable import VitalStride

@Suite("ExerciseThumbnailLoader")
struct ExerciseThumbnailLoaderTests {
    @Test("Decodes valid bundled 180x180 HEIC thumbnail and caches it")
    func decodesValidThumbnailAndHitsCache() async throws {
        let loader = ExerciseThumbnailLoader(maxCachedEntries: 8)
        let mediaKey = "0025-EIeI8Vf"

        let beforeCache = await loader.cachedImage(for: mediaKey)
        #expect(beforeCache == nil)

        let image = try #require(await loader.image(for: mediaKey, bundle: .main))
        #expect(image.width == 180)
        #expect(image.height == 180)

        let cached = await loader.cachedImage(for: mediaKey)
        #expect(cached != nil)
        #expect(cached?.width == 180)
        #expect(cached?.height == 180)
    }

    @Test("Returns nil safely for missing or empty mediaKey")
    func returnsNilForInvalidKeys() async {
        let loader = ExerciseThumbnailLoader(maxCachedEntries: 8)
        #expect(await loader.image(for: "", bundle: .main) == nil)
        #expect(await loader.image(for: "   ", bundle: .main) == nil)
        #expect(await loader.image(for: "nonexistent-media-key", bundle: .main) == nil)
    }

    @Test("Synchronous MainActor cache hits immediately after decode and respects LRU eviction")
    @MainActor
    func synchronousMainActorCacheHitsWithoutFlicker() async throws {
        let syncCache = ExerciseThumbnailMemoryCache(maxEntries: 2)
        let loader = ExerciseThumbnailLoader(maxCachedEntries: 4, syncCache: syncCache)
        let keyA = "0025-EIeI8Vf"
        let keyB = "0043-qXTaZnJ"
        let keyC = "0314-ns0SIbU"

        #expect(ExerciseThumbnailLoader.synchronousCachedImage(for: keyA, cache: syncCache) == nil)

        let decodedA = try #require(await loader.image(for: keyA, bundle: .main))
        let syncHitA = try #require(ExerciseThumbnailLoader.synchronousCachedImage(for: keyA, cache: syncCache))
        #expect(syncHitA.width == decodedA.width)
        #expect(syncHitA.height == decodedA.height)

        _ = try #require(await loader.image(for: keyB, bundle: .main))
        // Touch keyA so keyB becomes the least recently used entry.
        #expect(ExerciseThumbnailLoader.synchronousCachedImage(for: keyA, cache: syncCache) != nil)

        _ = try #require(await loader.image(for: keyC, bundle: .main))
        #expect(ExerciseThumbnailLoader.synchronousCachedImage(for: keyA, cache: syncCache) != nil)
        #expect(ExerciseThumbnailLoader.synchronousCachedImage(for: keyC, cache: syncCache) != nil)
        #expect(ExerciseThumbnailLoader.synchronousCachedImage(for: keyB, cache: syncCache) == nil)
    }

    @Test("Warm actor cache hit backfills MainActor synchronous cache so subsequent mounts render without flicker")
    @MainActor
    func warmActorCacheHitPromotesToSynchronousMainActorCache() async throws {
        let syncCache = ExerciseThumbnailMemoryCache(maxEntries: 4)
        let loader = ExerciseThumbnailLoader(maxCachedEntries: 4, syncCache: syncCache)
        let mediaKey = "0025-EIeI8Vf"

        _ = try #require(await loader.image(for: mediaKey, bundle: .main))
        // Simulate sync cache eviction while actor cache still retains the decoded image.
        syncCache.clear()
        #expect(ExerciseThumbnailLoader.synchronousCachedImage(for: mediaKey, cache: syncCache) == nil)

        // Warm actor cache lookup must return the image AND backfill the MainActor sync cache.
        let warmHit = try #require(await loader.cachedImage(for: mediaKey))
        let syncHit = try #require(ExerciseThumbnailLoader.synchronousCachedImage(for: mediaKey, cache: syncCache))
        #expect(syncHit.width == warmHit.width)
        #expect(syncHit.height == warmHit.height)
    }

    @Test("ExerciseThumbnailView hides stale image on A-to-B key switch and rejects cancelled/mismatched completions")
    func thumbnailViewRejectsStaleKeyAndCancelledCompletion() async throws {
        let loader = ExerciseThumbnailLoader(maxCachedEntries: 8)
        let keyA = "0025-EIeI8Vf"
        let keyB = "0043-qXTaZnJ"
        let imageA = try #require(await loader.image(for: keyA, bundle: .main))

        let loadedA = ExerciseThumbnailView.LoadedThumbnail(key: keyA, image: imageA)
        #expect(ExerciseThumbnailView.displayedImage(for: keyA, loadedThumbnail: loadedA) != nil)
        #expect(ExerciseThumbnailView.displayedImage(for: keyB, loadedThumbnail: loadedA) == nil)
        #expect(ExerciseThumbnailView.displayedImage(for: nil, loadedThumbnail: loadedA) == nil)

        #expect(
            ExerciseThumbnailView.resolvedThumbnail(
                requestedKey: keyA,
                currentMediaKey: keyB,
                isCancelled: false,
                image: imageA
            ) == nil
        )
        #expect(
            ExerciseThumbnailView.resolvedThumbnail(
                requestedKey: keyA,
                currentMediaKey: keyA,
                isCancelled: true,
                image: imageA
            ) == nil
        )
        let valid = ExerciseThumbnailView.resolvedThumbnail(
            requestedKey: keyA,
            currentMediaKey: keyA,
            isCancelled: false,
            image: imageA
        )
        #expect(valid?.key == keyA)

        // Task-entry clears must also respect cancellation and current key match.
        #expect(!ExerciseThumbnailView.shouldClearThumbnail(for: nil, isCancelled: true))
        #expect(!ExerciseThumbnailView.shouldClearThumbnail(for: keyB, isCancelled: false))
        #expect(ExerciseThumbnailView.shouldClearThumbnail(for: nil, isCancelled: false))
        #expect(ExerciseThumbnailView.shouldClearThumbnail(for: "", isCancelled: false))

        #expect(
            !ExerciseThumbnailView.shouldClearMismatchedThumbnail(
                requestedKey: keyA,
                currentMediaKey: keyB,
                isCancelled: false,
                loadedThumbnail: loadedA
            )
        )
        #expect(
            !ExerciseThumbnailView.shouldClearMismatchedThumbnail(
                requestedKey: keyB,
                currentMediaKey: keyB,
                isCancelled: true,
                loadedThumbnail: loadedA
            )
        )
        #expect(
            ExerciseThumbnailView.shouldClearMismatchedThumbnail(
                requestedKey: keyB,
                currentMediaKey: keyB,
                isCancelled: false,
                loadedThumbnail: loadedA
            )
        )
    }

    @Test("ThumbnailRequestTracker rejects stale generation tokens when newer requests arrive")
    @MainActor
    func thumbnailRequestTrackerRejectsStaleTokens() {
        let tracker = ExerciseThumbnailView.ThumbnailRequestTracker()
        let keyA = "0025-EIeI8Vf"
        let keyB = "0043-qXTaZnJ"

        let req1 = tracker.beginRequest(for: keyA)
        #expect(tracker.isCurrent(token: req1.token, normalizedKey: req1.normalizedKey, isCancelled: false))
        #expect(!tracker.isCurrent(token: req1.token, normalizedKey: req1.normalizedKey, isCancelled: true))

        // Newer request for keyB invalidates req1 even if req1 arrives uncancelled.
        let req2 = tracker.beginRequest(for: keyB)
        #expect(!tracker.isCurrent(token: req1.token, normalizedKey: req1.normalizedKey, isCancelled: false))
        #expect(tracker.isCurrent(token: req2.token, normalizedKey: req2.normalizedKey, isCancelled: false))

        // Returning to keyA increments generation so req1 (old token for same keyA) stays rejected.
        let req3 = tracker.beginRequest(for: keyA)
        #expect(!tracker.isCurrent(token: req1.token, normalizedKey: req1.normalizedKey, isCancelled: false))
        #expect(!tracker.isCurrent(token: req2.token, normalizedKey: req2.normalizedKey, isCancelled: false))
        #expect(tracker.isCurrent(token: req3.token, normalizedKey: req3.normalizedKey, isCancelled: false))

        // Nil/empty request invalidates req3 and only accepts the nil request's own token.
        let reqNil = tracker.beginRequest(for: "")
        #expect(reqNil.normalizedKey == nil)
        #expect(!tracker.isCurrent(token: req3.token, normalizedKey: req3.normalizedKey, isCancelled: false))
        #expect(tracker.isCurrent(token: reqNil.token, normalizedKey: nil, isCancelled: false))
    }
}
