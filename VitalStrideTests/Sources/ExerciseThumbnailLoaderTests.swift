import DesignKit
import Foundation
import SwiftUI
import Testing
@testable import VitalStride

private actor DecodeCancelProbe {
    struct Snapshot: Sendable {
        let didTimeout: Bool
        let observedDecodeCancellation: Bool
        let totalFrameCount: Int
        let visitedFrames: [Int]
    }

    private var startedContinuation: CheckedContinuation<Void, Never>?
    private var gateContinuation: CheckedContinuation<Void, Never>?
    private var gateOpened = false
    private var didTimeout = false
    private(set) var visitedFrames: [Int] = []
    private(set) var totalFrameCount: Int = 0
    private(set) var observedDecodeCancellation = false

    func waitUntilFirstFrameReached() async {
        if !visitedFrames.isEmpty {
            return
        }
        await withCheckedContinuation { continuation in
            startedContinuation = continuation
        }
    }

    func openGate() {
        gateOpened = true
        gateContinuation?.resume()
        gateContinuation = nil
    }

    func timeout() {
        guard !gateOpened, !observedDecodeCancellation else { return }
        didTimeout = true
        openGate()
    }

    private func recordCancellationAndOpenGate() {
        guard !didTimeout else { return }
        observedDecodeCancellation = true
        openGate()
    }

    func snapshot() -> Snapshot {
        Snapshot(
            didTimeout: didTimeout,
            observedDecodeCancellation: observedDecodeCancellation,
            totalFrameCount: totalFrameCount,
            visitedFrames: visitedFrames
        )
    }

    func onFrame(index: Int, total: Int) async {
        visitedFrames.append(index)
        totalFrameCount = total
        if index == 0 {
            startedContinuation?.resume()
            startedContinuation = nil
            if !gateOpened {
                await withTaskCancellationHandler {
                    if gateOpened {
                        return
                    }
                    if Task.isCancelled {
                        if !didTimeout {
                            observedDecodeCancellation = true
                        }
                        gateOpened = true
                        return
                    }
                    await withCheckedContinuation { continuation in
                        if gateOpened {
                            continuation.resume()
                        } else if Task.isCancelled {
                            if !didTimeout {
                                observedDecodeCancellation = true
                            }
                            gateOpened = true
                            continuation.resume()
                        } else {
                            gateContinuation = continuation
                        }
                    }
                } onCancel: {
                    Task {
                        await self.recordCancellationAndOpenGate()
                    }
                }
            }
            if Task.isCancelled, !didTimeout {
                observedDecodeCancellation = true
            }
        }
    }
}

@Suite("ExerciseThumbnailLoader")
struct ExerciseThumbnailLoaderTests {
    @Test("Detail plate resolves static 180x180 HEIC synchronously on cold cache with zero placeholder flash")
    @MainActor
    func coldCacheDetailThumbnailRendersStaticFirstFrameSynchronously() throws {
        let coldCache = ExerciseThumbnailMemoryCache(maxEntries: 8)
        let mediaKey = "0553-blBXysN"

        #expect(ExerciseThumbnailLoader.synchronousCachedImage(for: mediaKey, cache: coldCache) == nil)

        let immediateImage = try #require(
            ExerciseAnimatedThumbnailView.resolveInitialStaticImage(
                for: mediaKey,
                bundle: .main,
                cache: coldCache
            )
        )
        #expect(immediateImage.width == 180)
        #expect(immediateImage.height == 180)
        #expect(ExerciseThumbnailLoader.synchronousCachedImage(for: mediaKey, cache: coldCache) != nil)

        // Render the SwiftUI detail plate synchronously on a brand-new cold cache without awaiting `.task`.
        let renderColdCache = ExerciseThumbnailMemoryCache(maxEntries: 8)
        let renderKey = "2143-RSOsp5d"
        #expect(ExerciseThumbnailLoader.synchronousCachedImage(for: renderKey, cache: renderColdCache) == nil)

        let view = ExerciseAnimatedThumbnailView(
            mediaKey: renderKey,
            size: 180,
            cornerRadius: 20,
            bundle: .main,
            syncCache: renderColdCache
        )
        .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)

        let renderer = ImageRenderer(content: view)
        renderer.scale = 1.0
        let renderedCGImage = try #require(renderer.cgImage)
        #expect(renderedCGImage.width == 180)
        #expect(renderedCGImage.height == 180)
        #expect(
            ExerciseThumbnailLoader.synchronousCachedImage(for: renderKey, cache: renderColdCache) != nil,
            "First synchronous SwiftUI render pass must decode and populate cold cache without placeholder flash"
        )

        #expect(ExerciseAnimatedThumbnailView.resolveInitialStaticImage(for: nil, bundle: .main, cache: renderColdCache) == nil)
        #expect(ExerciseAnimatedThumbnailView.resolveInitialStaticImage(for: "  ", bundle: .main, cache: renderColdCache) == nil)
        #expect(ExerciseAnimatedThumbnailView.resolveInitialStaticImage(for: "missing-key", bundle: .main, cache: renderColdCache) == nil)
    }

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

    @Test("Cancelling animated WebP request cancels underlying decode task before remaining frames allocate")
    func cancellingAnimatedLoadStopsInFlightDecodingImmediately() async throws {
        let probe = DecodeCancelProbe()
        let loader = ExerciseAnimatedThumbnailLoader { index, total in
            await probe.onFrame(index: index, total: total)
        }

        let callerTask = Task {
            await loader.frames(for: "0043-qXTaZnJ", bundle: .main)
        }

        await probe.waitUntilFirstFrameReached()
        #expect(await loader.inFlightCount() == 1)

        callerTask.cancel()

        // Safety valve so a broken cancellation fails fast rather than hanging CI.
        let watchdog = Task {
            do {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                await probe.timeout()
            } catch {
                return
            }
        }
        let cancelledResult = await callerTask.value
        await loader.waitUntilAllDecodeTasksFinish()
        watchdog.cancel()
        _ = await watchdog.value
        let snapshot = await probe.snapshot()

        #expect(cancelledResult.isEmpty)
        #expect(!snapshot.didTimeout, "Decode cancellation timed out instead of unwinding promptly")
        #expect(snapshot.observedDecodeCancellation, "Underlying WebP decode task must observe Task cancellation")
        #expect(snapshot.totalFrameCount >= 2)
        #expect(snapshot.visitedFrames == [0], "Decoder must stop at frame 0 instead of decoding remaining frames")
        #expect(await loader.inFlightCount() == 0)
    }

    @Test("Coalesced animated WebP requests keep shared decode alive until the last waiter cancels")
    func coalescedWaiterCancellationPreservesActiveWaiter() async throws {
        let probe = DecodeCancelProbe()
        let loader = ExerciseAnimatedThumbnailLoader { index, total in
            await probe.onFrame(index: index, total: total)
        }

        let waiterA = Task {
            await loader.frames(for: "0043-qXTaZnJ", bundle: .main)
        }
        await probe.waitUntilFirstFrameReached()

        let waiterB = Task {
            await loader.frames(for: "0043-qXTaZnJ", bundle: .main)
        }
        while await loader.waiterCount(for: "0043-qXTaZnJ", bundle: .main) < 2 {
            await Task.yield()
        }
        #expect(await loader.inFlightCount() == 1)
        #expect(await loader.waiterCount(for: "0043-qXTaZnJ", bundle: .main) == 2)

        waiterA.cancel()
        let resultA = await waiterA.value
        #expect(resultA.isEmpty)
        #expect(await loader.waiterCount(for: "0043-qXTaZnJ", bundle: .main) == 1)
        #expect(!(await probe.observedDecodeCancellation), "Shared decode must stay alive while waiterB is still awaiting")

        await probe.openGate()
        let resultB = await waiterB.value
        await loader.waitUntilAllDecodeTasksFinish()
        #expect(resultB.count >= 2)
        #expect(await loader.inFlightCount() == 0)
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
