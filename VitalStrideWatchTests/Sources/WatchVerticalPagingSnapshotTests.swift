import DesignKit
import HealthKitService
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@testable import VitalStrideWatch_Watch_App

@MainActor
final class WatchVerticalPagingSnapshotTests: XCTestCase {
    func test_renderFiveWatch46mmScreens_preserveDimensionsAndTopRightClockClearance() throws {
        let outputDir = ProcessInfo.processInfo.environment["WATCH_SNAPSHOT_DIR"]
        if let outputDir, !outputDir.isEmpty {
            try FileManager.default.createDirectory(
                atPath: outputDir,
                withIntermediateDirectories: true
            )
        }

        let now = Date()
        let nextSet = WatchNextSetDisplay(
            id: UUID(),
            index: 2,
            total: 4,
            exerciseName: "Incline Dumbbell Press",
            targetReps: 10,
            targetWeightKg: 24,
            isLastSetOfWorkout: false
        )

        // 1. Page 1: Set Focus (active set, no rest countdown)
        let page1SetState = WatchInWorkoutViewPreview.makeState(
            preset: .fullInfo,
            hr: .connected(bpm: 132, zone: 3),
            nextSet: nextSet,
            elapsed: 1458,
            setsDone: 9,
            setsTotal: 16,
            avg: 132,
            peak: 158,
            activeEnergyKcal: 246,
            isPaused: false,
            restEndsAt: nil,
            nextExerciseName: "Cable Lateral Raise",
            nextExerciseSummary: "4 组 · 12 kg × 15"
        )
        try renderAndVerifyWatch46mm(
            WatchInWorkoutCore(display: page1SetState),
            filename: "watch-page1-set-46mm.png",
            outputDir: outputDir
        )

        // 2. Page 1: Rest Countdown active (`restEndsAt = now + 72s`)
        let page1RestState = WatchInWorkoutViewPreview.makeState(
            preset: .fullInfo,
            hr: .connected(bpm: 124, zone: 2),
            nextSet: nextSet,
            elapsed: 1485,
            setsDone: 9,
            setsTotal: 16,
            avg: 132,
            peak: 158,
            activeEnergyKcal: 246,
            isPaused: false,
            restEndsAt: now.addingTimeInterval(72),
            nextExerciseName: "Cable Lateral Raise",
            nextExerciseSummary: "4 组 · 12 kg × 15"
        )
        try renderAndVerifyWatch46mm(
            WatchInWorkoutCore(display: page1RestState),
            filename: "watch-page1-rest-46mm.png",
            outputDir: outputDir
        )

        // 3. Page 2: Z1–Z5 Spectrum + Avg/Peak + Active kcal
        try renderAndVerifyWatch46mm(
            WatchHRMetabolicPageModule(
                hr: .connected(bpm: 148, zone: 4),
                averageBPM: 132,
                peakBPM: 158,
                activeEnergyKcal: 246
            ),
            filename: "watch-page2-hr-kcal-46mm.png",
            outputDir: outputDir
        )

        // 4. Page 3: Progress Ring + Up Next
        try renderAndVerifyWatch46mm(
            WatchProgressUpNextPageModule(
                progress: WatchProgressDisplay(completedSetCount: 9, totalSetCount: 16),
                nextExerciseName: "Cable Lateral Raise",
                nextExerciseSummary: "4 组 · 12 kg × 15"
            ),
            filename: "watch-page3-progress-upnext-46mm.png",
            outputDir: outputDir
        )

        // 5. Leading Controls Page: Pause / End & Save
        try renderAndVerifyWatch46mm(
            WatchControlsPageModule(
                isPaused: false,
                isSaving: false
            ),
            filename: "watch-controls-left-46mm.png",
            outputDir: outputDir
        )
    }

    private func renderAndVerifyWatch46mm<V: View>(
        _ view: V,
        filename: String,
        outputDir: String?
    ) throws {
        // Apple Watch Series 12 46mm = 208x248 pt @2x = 416x496 px.
        let root = view
            .frame(width: 208, height: 248)
            .environment(\.locale, Locale(identifier: "zh-Hans"))
            .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)

        let renderer = ImageRenderer(content: root)
        renderer.scale = 2.0
        renderer.proposedSize = ProposedViewSize(width: 208, height: 248)

        let cgImage = try XCTUnwrap(renderer.cgImage, "Failed to render CGImage for \(filename)")
        XCTAssertEqual(cgImage.width, 416, "\(filename) width should be 416px")
        XCTAssertEqual(cgImage.height, 496, "\(filename) height should be 496px")

        // Verify top-right system clock safe area [x: 240..415, y: 0..44] is 100% black.
        let nonBlackInTopRight = countNonBlackPixels(in: cgImage, minX: 240, maxX: 416, minY: 0, maxY: 44)
        XCTAssertEqual(
            nonBlackInTopRight,
            0,
            "\(filename) must keep top-right quadrant 100% clear for watchOS system clock"
        )

        let pngData = try encodePNG(cgImage, filename: filename)
        XCTAssertGreaterThan(pngData.count, 1024, "\(filename) PNG payload unexpectedly tiny")

        if let outputDir, !outputDir.isEmpty {
            let destination = URL(fileURLWithPath: outputDir).appendingPathComponent(filename)
            try pngData.write(to: destination, options: .atomic)
            XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
        }
    }

    private func encodePNG(_ cgImage: CGImage, filename: String) throws -> Data {
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            XCTFail("Failed to create PNG image destination for \(filename)")
            return Data()
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            XCTFail("Failed to finalize PNG encoding for \(filename)")
            return Data()
        }
        return mutableData as Data
    }

    private func countNonBlackPixels(
        in cgImage: CGImage,
        minX: Int,
        maxX: Int,
        minY: Int,
        maxY: Int
    ) -> Int {
        let width = cgImage.width
        let height = cgImage.height
        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: &buffer,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: bytesPerRow,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            return -1
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var nonBlack = 0
        for y in max(0, minY)..<min(height, maxY) {
            for x in max(0, minX)..<min(width, maxX) {
                let offset = y * bytesPerRow + x * bytesPerPixel
                if buffer[offset] > 8 || buffer[offset + 1] > 8 || buffer[offset + 2] > 8 {
                    nonBlack += 1
                }
            }
        }
        return nonBlack
    }
}
