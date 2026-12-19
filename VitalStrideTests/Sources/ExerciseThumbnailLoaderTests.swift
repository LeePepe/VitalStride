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
}
