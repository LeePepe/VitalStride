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
}
