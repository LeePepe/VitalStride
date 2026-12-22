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

    @Test("ExerciseAnimatedThumbnailLoader decodes bundled 180x180 animated WebP frames and returns empty for invalid keys")
    func animatedLoaderDecodesBundledWebPFrames() async throws {
        let animatedLoader = ExerciseAnimatedThumbnailLoader()
        let frames = await animatedLoader.frames(for: "0043-qXTaZnJ", bundle: .main)
        #expect(frames.count >= 2)
        for frame in frames {
            #expect(frame.image.width == 180)
            #expect(frame.image.height == 180)
            #expect(frame.duration >= ExerciseAnimationPlaybackState.minimumFrameDuration)
            #expect(frame.duration <= ExerciseAnimationPlaybackState.maximumFrameDuration)
        }

        #expect(await animatedLoader.frames(for: "", bundle: .main).isEmpty)
        #expect(await animatedLoader.frames(for: "   ", bundle: .main).isEmpty)
        #expect(await animatedLoader.frames(for: "nonexistent-webp-key", bundle: .main).isEmpty)
    }

    @Test("ExerciseAnimationPlaybackState loops frames, toggles pause, degrades to static under Reduce Motion, and releases frames on reset")
    func animationPlaybackStateMachineAndReduceMotion() async throws {
        let animatedLoader = ExerciseAnimatedThumbnailLoader()
        let decoded = await animatedLoader.frames(for: "0043-qXTaZnJ", bundle: .main)
        let sampleFrames = Array(decoded.prefix(3))
        #expect(sampleFrames.count == 3)

        var state = ExerciseAnimationPlaybackState()
        #expect(!state.hasAnimation)
        #expect(!state.isAnimating)
        #expect(state.displayedFrameImage == nil)

        state.load(mediaKey: "0043-qXTaZnJ", frames: sampleFrames, reduceMotion: false)
        #expect(state.hasAnimation)
        #expect(state.canTogglePlayback)
        #expect(state.isAnimating)
        #expect(state.currentFrameIndex == 0)
        #expect(state.displayedFrameImage != nil)

        state.advanceFrame()
        #expect(state.currentFrameIndex == 1)
        state.advanceFrame()
        #expect(state.currentFrameIndex == 2)
        state.advanceFrame()
        #expect(state.currentFrameIndex == 0, "Playback must loop cleanly back to frame 0")

        // Pause stops frame stepping; resume continues cleanly.
        state.togglePause()
        #expect(state.isUserPaused)
        #expect(!state.isAnimating)
        state.advanceFrame()
        #expect(state.currentFrameIndex == 0)
        state.togglePause()
        #expect(!state.isUserPaused)
        #expect(state.isAnimating)

        // Enabling Reduce Motion degrades immediately to static first frame and drops decoded frames.
        state.setReduceMotion(true)
        #expect(state.reduceMotion)
        #expect(!state.isAnimating)
        #expect(!state.canTogglePlayback)
        #expect(state.displayedFrameImage == nil)
        #expect(state.frames.isEmpty)

        // Loading while Reduce Motion is active keeps frames empty so static .heic plate renders.
        state.load(mediaKey: "0043-qXTaZnJ", frames: sampleFrames, reduceMotion: true)
        #expect(state.frames.isEmpty)
        #expect(!state.isAnimating)

        // Sheet dismissal reset releases all frames and mediaKey state.
        state.load(mediaKey: "0043-qXTaZnJ", frames: sampleFrames, reduceMotion: false)
        #expect(state.frames.count == 3)
        state.reset()
        #expect(state.mediaKey == nil)
        #expect(state.frames.isEmpty)
        #expect(!state.isAnimating)
    }
}
