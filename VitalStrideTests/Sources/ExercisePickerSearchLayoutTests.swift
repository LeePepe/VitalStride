import DesignKit
import SwiftData
import SwiftUI
import Testing
import VitalModels
#if canImport(UIKit)
import UIKit
#endif
@testable import VitalStride

@Suite("ExercisePicker single-row search dock", .serialized)
struct ExercisePickerSearchLayoutTests {
    #if canImport(UIKit)
    @Test("Production search, create and done controls stay in one row at phone widths")
    @MainActor
    func dockStaysInOneRow() {
        for width: CGFloat in [296, 369, 406, 720] {
            for query in ["", "bench", "no results"] {
                let bar = PickerBottomBar(
                    searchText: .constant(query), selectedCount: 3, isMultiSelect: true,
                    onCreate: {}, onConfirm: {}
                )
                #expect(bar.isShowingExpandedSearch)
                let host = UIHostingController(rootView: bar.designTheme())
                let size = host.sizeThatFits(in: CGSize(width: width, height: .infinity))
                #expect(size.width <= width + 1)
                #expect(size.height >= 44)
                #expect(size.height <= 64, "Dock must remain a single control row at \(width)pt")
            }
            let expandedEmptyBar = PickerBottomBar(
                searchText: .constant(""), selectedCount: 3, isMultiSelect: true,
                isSearchExpanded: true, onCreate: {}, onConfirm: {}
            )
            #expect(expandedEmptyBar.isShowingExpandedSearch)
            let expandedHost = UIHostingController(rootView: expandedEmptyBar.designTheme())
            let expandedSize = expandedHost.sizeThatFits(in: CGSize(width: width, height: .infinity))
            #expect(expandedSize.width <= width + 1)
            #expect(expandedSize.height >= 44)
            #expect(expandedSize.height <= 64)
        }
    }

    @Test("Rendered picker evidence: light, dark, filtered empty and accessibility size")
    @MainActor
    func renderPickerEvidence() async throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        for (name, group, equipment) in [
            ("Bench Press", MuscleGroup.chest, Equipment.barbell),
            ("Incline Press", .chest, .barbell),
            ("Goblet Squat", .legs, .dumbbell),
            ("Dumbbell Row", .back, .dumbbell),
            ("Cable Fly", .chest, .cable),
            ("Cable Row", .back, .cable),
            ("Push Up", .chest, .bodyweight)
        ] {
            container.mainContext.insert(Exercise(nameEn: name, nameZh: name,
                                                   muscleGroup: group, equipment: equipment))
        }
        try container.mainContext.save()
        for (name, scheme, size, group) in [
            ("light", ColorScheme.light, DynamicTypeSize.large, MuscleGroup?.none),
            ("dark", .dark, .large, nil),
            ("empty", .light, .large, .arms),
            ("accessibility", .dark, .accessibility1, nil)
        ] {
            let view = ExercisePickerView(initialMuscleGroup: group, onSelect: { _ in })
                .modelContainer(container)
                .dynamicTypeSize(size)
                .preferredColorScheme(scheme)
                .designTheme()
            let image = try await TK1SnapshotRenderer.render(
                view, size: CGSize(width: 393, height: 852), appearance: scheme
            ) { root in
                if size.isAccessibilitySize {
                    try await revealBottomExerciseRow(in: root)
                }
            }
            let data = try #require(image.pngData())
            #expect(image.cgImage?.width == 1179)
            #expect(image.cgImage?.height == 2556)
            let output = TK1SnapshotRenderer.outputDirectory
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let path = output.appendingPathComponent(
                "tk1-exercise-picker-\(name)-393x852.png"
            )
            try data.write(to: path)
            Attachment.record(Array(data), named: "vswr-t2-picker-\(name).png")
            #expect(data.count > 15_000)
        }
    }

    @Test("Rendered v7 alias search evidence on iPhone 17 Simulator: 对握, V把, 双头绳, 龙门架")
    @MainActor
    func renderCatalogV7AliasSearchEvidence() async throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let suiteName = "com.vitalstride.test.AliasSearchSnapshots.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        ExerciseSeeder.seedIfNeeded(context: container.mainContext, userDefaults: defaults)
        let seededCount = try container.mainContext.fetchCount(FetchDescriptor<Exercise>())
        #expect(seededCount == 340)

        let queries: [(slug: String, text: String)] = [
            ("neutral-grip", "对握"),
            ("v-bar", "V把"),
            ("tricep-rope", "双头绳"),
            ("cable-crossover", "龙门架"),
        ]
        let output = TK1SnapshotRenderer.outputDirectory
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        for entry in queries {
            let view = ExercisePickerView(
                initialSearchExpanded: true,
                initialSearchText: entry.text,
                onSelect: { _ in }
            )
            .modelContainer(container)
            .environment(\.locale, Locale(identifier: "zh-Hans"))
            .preferredColorScheme(.light)
            .designTheme()

            let image = try await TK1SnapshotRenderer.render(
                view,
                size: CGSize(width: 393, height: 852),
                appearance: .light
            )
            let data = try #require(image.pngData())
            #expect(image.cgImage?.width == 1179)
            #expect(image.cgImage?.height == 2556)
            #expect(data.count > 15_000)
            let path = output.appendingPathComponent("picker-search-\(entry.slug)-393x852.png")
            try data.write(to: path)
            Attachment.record(Array(data), named: "picker-search-\(entry.slug).png")
        }
    }

    @Test("Rendered full-catalog ExercisePickerView v04-B in light and dark appearance")
    @MainActor
    func renderFullCatalogV04BLightAndDark() async throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let suiteName = "com.vitalstride.test.V04BSnapshots.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        ExerciseSeeder.seedIfNeeded(context: container.mainContext, userDefaults: defaults)
        // Seed completed workout history for top exercises so real "间隔 X 次 · 已练 Y 次"
        // training history subtitles render inside the 390pt card layout.
        let seededExercises = try container.mainContext.fetch(FetchDescriptor<Exercise>())
        let bandExercises = seededExercises.filter { $0.equipment == .band }.prefix(3)
        for offset in 0..<4 {
            let start = Date(timeIntervalSince1970: 1_735_689_600 + Double(offset) * 86_400)
            let workout = Workout(
                type: .strength,
                startDate: start,
                endDate: start.addingTimeInterval(3_600),
                source: .recorded
            )
            container.mainContext.insert(workout)
            if offset < 2 {
                for (idx, exercise) in bandExercises.enumerated() {
                    let entry = WorkoutExercise(order: idx, exercise: exercise)
                    entry.workout = workout
                    container.mainContext.insert(entry)
                }
            }
        }
        try container.mainContext.save()
        let output = TK1SnapshotRenderer.outputDirectory
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        for (slug, scheme): (String, ColorScheme) in [("light", .light), ("dark", .dark)] {
            var recordedFrames: [String: CGRect] = [:]
            let view = ExercisePickerView(onSelect: { _ in })
                .modelContainer(container)
                .environment(\.locale, Locale(identifier: "zh-Hans"))
                .environment(\.exercisePickerLayoutFrameReporter) { key, rect in
                    recordedFrames[key] = rect
                }
                .preferredColorScheme(scheme)
                .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)

            let image = try await TK1SnapshotRenderer.render(
                view,
                size: CGSize(width: 390, height: 844),
                appearance: scheme
            ) { _ in
                try await Task.sleep(for: .milliseconds(350))
                let cardFrames = recordedFrames
                    .filter { $0.key.hasPrefix("card:") }
                    .map(\.value)
                let renderedSubtitles = recordedFrames.keys
                    .filter { $0.hasPrefix("subtitle:") }
                    .map { String($0.dropFirst("subtitle:".count)) }
                let expectedHistoryBadge = try #require(
                    ExercisePickerView.trainingHistoryBadgeText(
                        for: ExerciseTrainingHistoryStats(
                            trainedSessionCount: 2,
                            sessionsSinceLastTrained: 2
                        )
                    ),
                    "Expected non-nil localized training history badge for seeded stats"
                )
                #expect(!expectedHistoryBadge.isEmpty)
                var matchedSubtitle: String?
                for subtitle in renderedSubtitles where subtitle.contains(expectedHistoryBadge) {
                    matchedSubtitle = subtitle
                    break
                }
                _ = try #require(
                    matchedSubtitle,
                    "Expected rendered training history subtitle containing '\(expectedHistoryBadge)', got \(renderedSubtitles)"
                )
                let indexBarFrame = try #require(
                    recordedFrames["index_bar"],
                    "Expected rendered EquipmentIndexBar hit frame to exist"
                )
                #expect(indexBarFrame.width >= 44)
                _ = try #require(cardFrames.first, "Expected rendered ExerciseCard frames to exist")
                for cardFrame in cardFrames {
                    #expect(
                        cardFrame.maxX <= indexBarFrame.minX + 0.5,
                        "Rendered card maxX (\(cardFrame.maxX)) overlapped index bar minX (\(indexBarFrame.minX))"
                    )
                }
            }
            let data = try #require(image.pngData())
            #expect(data.count > 15_000)
            #expect(image.cgImage?.width == 1170)
            #expect(image.cgImage?.height == 2532)
            try data.write(to: output.appendingPathComponent("layer3-full-\(slug).png"))
            Attachment.record(Array(data), named: "layer3-full-\(slug).png")
        }

        // Verify selection indicator contract across single vs multiple modes,
        // 390pt text column width, accessibility 1-column reflow, and zero index-bar hit overlap.
        #expect(!ExercisePickerView.showsSelectionIndicator(isMultiSelect: false))
        #expect(ExercisePickerView.showsSelectionIndicator(isMultiSelect: true))
        #expect(ExercisePickerView.cardTextColumnWidth(containerWidth: 390, showsIndexBar: true) >= 88)
        #expect(ExercisePickerView.columnCount(dynamicTypeSize: .accessibility1, sizeCategory: .large) == 1)
        #expect(
            ExercisePickerView.cardGridContentMaxX(containerWidth: 390, showsIndexBar: true)
                <= ExercisePickerView.equipmentIndexBarHitMinX(containerWidth: 390)
        )
    }

    /// At accessibility sizes the fixture is taller than the viewport. Scroll
    /// the real grid to its final row to verify Cable Row's full title and
    /// metadata, plus the bottom clearance provided by the production dock.
    @MainActor
    private func revealBottomExerciseRow(in root: UIView) async throws {
        func scrollViews(in view: UIView) -> [UIScrollView] {
            (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
        }
        let grids = scrollViews(in: root).filter {
            $0.bounds.width > root.bounds.width / 2 && $0.bounds.height > root.bounds.height / 2
        }
        let grid = try #require(grids.first)
        #expect(grids.count == 1)
        let bottom = max(-grid.adjustedContentInset.top,
                         grid.contentSize.height - grid.bounds.height + grid.adjustedContentInset.bottom)
        grid.setContentOffset(CGPoint(x: grid.contentOffset.x, y: bottom), animated: false)
        // Pump run loop frames so the single-layer LazyVGrid lays out the
        // newly revealed bottom rows before snapshotting.
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(50))
            TK1SnapshotRenderer.pumpRunLoop()
            grid.layoutIfNeeded()
        }
        #expect(grid.contentOffset.y == bottom)
    }
    #endif
}
