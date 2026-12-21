import Charts
import DesignKit
import HealthKitService
import SwiftUI
import VitalModels
import os

// MARK: - Models

struct WeightDataPoint: Identifiable, Equatable, Sendable {
    let date: Date
    let weight: Double
    var id: Date { date }
}

struct WeightStatistics: Equatable, Sendable {
    let latest: Double?
    let change: Double?
    let max: Double?
    let min: Double?
}

// MARK: - Weight Analyzer

enum WeightAnalyzer {
    static func extractWeightPoints(
        from dataPoints: [HealthDataPoint],
        in interval: DateInterval
    ) -> [WeightDataPoint] {
        dataPoints
            .filter { $0.sampleType == .bodyMass && $0.startDate >= interval.start && $0.startDate < interval.end }
            .map { WeightDataPoint(date: $0.startDate, weight: $0.value) }
            .sorted { $0.date < $1.date }
    }

    static func computeStatistics(from points: [WeightDataPoint]) -> WeightStatistics {
        guard !points.isEmpty else {
            return WeightStatistics(latest: nil, change: nil, max: nil, min: nil)
        }
        let sorted = points.sorted { $0.date < $1.date }
        let latest = sorted.last?.weight
        let change: Double? = if sorted.count >= 2,
                                 let first = sorted.first?.weight,
                                 let last = sorted.last?.weight {
            last - first
        } else {
            nil
        }
        let maxVal = sorted.map(\.weight).max()
        let minVal = sorted.map(\.weight).min()
        return WeightStatistics(latest: latest, change: change, max: maxVal, min: minVal)
    }

    static func movingAverage(
        of points: [WeightDataPoint],
        windowSize: Int = 7,
        displayInterval: DateInterval? = nil,
        calendar: Calendar = .current
    ) -> [WeightDataPoint] {
        guard !points.isEmpty else { return [] }
        let smoothed = BodyCompositionAnalyticsCalculator.calendarSmoothedWeightSeries(
            dailyWeights: points.map { (day: $0.date, weightKg: $0.weight) },
            windowDays: windowSize,
            calendar: calendar
        )
        let mapped = smoothed.map {
            WeightDataPoint(date: $0.day, weight: $0.smoothedWeightKg)
        }
        guard let displayInterval else { return mapped }
        let displayStartDay = calendar.startOfDay(for: displayInterval.start)
        return mapped.filter { $0.date >= displayStartDay && $0.date < displayInterval.end }
    }

    static func warmupInterval(
        for interval: DateInterval,
        windowSize: Int = 7,
        calendar: Calendar = .current
    ) -> DateInterval {
        let warmupDays = max(0, windowSize - 1)
        let intervalStartDay = calendar.startOfDay(for: interval.start)
        let warmupStart = calendar.date(byAdding: .day, value: -warmupDays, to: intervalStartDay)
            ?? intervalStartDay.addingTimeInterval(TimeInterval(-warmupDays * 86_400))
        return DateInterval(start: warmupStart, end: interval.end)
    }

    static func nearest(
        to targetDate: Date,
        in points: [WeightDataPoint]
    ) -> WeightDataPoint? {
        points.min { a, b in
            abs(a.date.timeIntervalSince(targetDate)) < abs(b.date.timeIntervalSince(targetDate))
        }
    }
}

// MARK: - BodyWeightSection

struct BodyWeightSection: View {
    let range: TimeRange

    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .kg
    @State private var dataPoints: [WeightDataPoint] = []
    @State private var trendPoints: [WeightDataPoint] = []
    @State private var statistics: WeightStatistics = WeightStatistics(latest: nil, change: nil, max: nil, min: nil)
    @State private var isLoading = true
    @State private var fetchError: (any Error)?
    @Environment(\.healthDataCache) private var cache
    @Environment(\.theme) private var theme

    private let logger = Logger(subsystem: "com.vitalstride", category: "BodyWeightSection")

    private func displayWeight(_ kgValue: Double) -> Double {
        weightUnit == .lb ? kgValue * 2.20462 : kgValue
    }

    var body: some View {
        DataSectionCard(
            title: String(localized: "体重", comment: "Body weight section"),
            systemImage: "scalemass.fill",
            destination: BodyWeightDetailView()
        ) {
            content
        }
        .task(id: range) {
            await loadData()
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            ProgressView()
                .frame(height: 120)
                .frame(maxWidth: .infinity)
        } else if fetchError != nil {
            VStack(spacing: 4) {
                Image(systemName: "scalemass")
                    .font(.title3)
                    .foregroundStyle(theme.secondaryForeground)
                Text(String(localized: "无法加载体重数据", comment: "Body weight load error"))
                    .font(.caption)
                    .foregroundStyle(theme.secondaryForeground)
            }
            .frame(height: 120)
            .frame(maxWidth: .infinity)
        } else if dataPoints.isEmpty {
            VStack(spacing: 4) {
                Image(systemName: "scalemass")
                    .font(.title3)
                    .foregroundStyle(theme.secondaryForeground)
                Text(String(localized: "暂无体重数据", comment: "No body weight data"))
                    .font(.caption)
                    .foregroundStyle(theme.secondaryForeground)
            }
            .frame(height: 120)
            .frame(maxWidth: .infinity)
        } else {
            BodyWeightChartView(
                dataPoints: dataPoints,
                trendPoints: trendPoints,
                range: range,
                compact: true
            )
            .frame(height: 120)
            statsSummary
        }
    }

    private var statsSummary: some View {
        HStack {
            if let latest = statistics.latest {
                StatItemDouble(
                    label: String(localized: "最新", comment: "Latest weight"),
                    value: displayWeight(latest),
                    unit: weightUnit.rawValue
                )
            }
            Spacer()
            if let change = statistics.change {
                StatItemDouble(
                    label: String(localized: "变化", comment: "Weight change"),
                    value: displayWeight(change),
                    unit: weightUnit.rawValue,
                    showSign: true
                )
            }
            Spacer()
            if let maxVal = statistics.max {
                StatItemDouble(
                    label: String(localized: "最高", comment: "Maximum weight"),
                    value: displayWeight(maxVal),
                    unit: weightUnit.rawValue
                )
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(statsAccessibilityLabel)
    }

    private var statsAccessibilityLabel: String {
        let unit = weightUnit.a11yName
        var parts: [String] = []
        if let latest = statistics.latest {
            parts.append(String(localized: "最新体重 \(formatted(displayWeight(latest))) \(unit)", comment: "Latest weight a11y"))
        }
        if let change = statistics.change {
            let sign = change >= 0 ? "+" : ""
            parts.append(String(localized: "变化 \(sign)\(formatted(displayWeight(change))) \(unit)", comment: "Weight change a11y"))
        }
        if let maxVal = statistics.max {
            parts.append(String(localized: "最高 \(formatted(displayWeight(maxVal))) \(unit)", comment: "Max weight a11y"))
        }
        return parts.joined(separator: ", ")
    }

    private func formatted(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }

    private func loadData() async {
        isLoading = true
        fetchError = nil
        let start = ContinuousClock.now
        let interval = range.dateInterval()

        do {
            let queryInterval = WeightAnalyzer.warmupInterval(for: interval)
            let rawPoints = try await cache.data(for: .bodyMass, in: queryInterval)
            guard !Task.isCancelled else { return }

            let points = WeightAnalyzer.extractWeightPoints(from: rawPoints, in: interval)
            let warmupPoints = WeightAnalyzer.extractWeightPoints(from: rawPoints, in: queryInterval)
            let trend = WeightAnalyzer.movingAverage(of: warmupPoints, displayInterval: interval)
            let stats = WeightAnalyzer.computeStatistics(from: points)

            dataPoints = points
            trendPoints = trend
            statistics = stats

            let elapsed = ContinuousClock.now - start
            let ms = elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000
            logger.info("render dataPoints=\(points.count) ms=\(ms) range=\(range.rawValue)")
        } catch {
            guard !Task.isCancelled else { return }
            logger.error("loadData failed: \(error.localizedDescription)")
            fetchError = error
            dataPoints = []
            trendPoints = []
            statistics = WeightStatistics(latest: nil, change: nil, max: nil, min: nil)
        }

        isLoading = false
    }
}

// MARK: - Stat Item (Double)

private struct StatItemDouble: View {
    let label: String
    let value: Double
    let unit: String
    var showSign: Bool = false
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 2) {
            Text(label)
                .font(TypeScale.meta)
                .foregroundStyle(theme.secondaryForeground)
            Text(formattedValue)
                .font(TypeScale.title)
                .foregroundStyle(showSign ? (value >= 0 ? theme.critical : theme.success) : theme.foreground)
            Text(unit)
                .font(TypeScale.meta)
                .foregroundStyle(theme.secondaryForeground)
        }
    }

    private var formattedValue: String {
        let formatted = value.formatted(.number.precision(.fractionLength(1)))
        if showSign && value > 0 {
            return "+\(formatted)"
        }
        return formatted
    }
}

// MARK: - Body Weight Chart

struct BodyWeightChartView: View {
    let dataPoints: [WeightDataPoint]
    let trendPoints: [WeightDataPoint]
    let range: TimeRange
    let compact: Bool

    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .kg
    @State private var selectedDate: Date?
    @Environment(\.theme) private var theme

    private var selectedPoint: WeightDataPoint? {
        guard let selectedDate else { return nil }
        return WeightAnalyzer.nearest(to: selectedDate, in: dataPoints)
    }

    private func displayWeight(_ kgValue: Double) -> Double {
        weightUnit == .lb ? kgValue * 2.20462 : kgValue
    }

    private func formattedWeight(_ kgValue: Double) -> String {
        displayWeight(kgValue).formatted(.number.precision(.fractionLength(1)))
    }

    var body: some View {
        Chart {
            ForEach(trendPoints) { point in
                LineMark(
                    x: .value(
                        String(localized: "日期", comment: "Date axis"),
                        point.date
                    ),
                    y: .value(
                        String(localized: "趋势", comment: "Trend axis"),
                        displayWeight(point.weight)
                    )
                )
                .foregroundStyle(theme.chart(0).opacity(0.5))
                .lineStyle(StrokeStyle(lineWidth: 2))
                .interpolationMethod(.catmullRom)
            }
            .symbol(.circle)
            .symbolSize(0)

            ForEach(dataPoints) { point in
                LineMark(
                    x: .value(
                        String(localized: "日期", comment: "Date axis"),
                        point.date
                    ),
                    y: .value(
                        String(localized: "体重", comment: "Weight axis"),
                        displayWeight(point.weight)
                    )
                )
                .foregroundStyle(theme.chart(0))
                .interpolationMethod(.catmullRom)
            }
            .symbol(.circle)
            .symbolSize(compact ? 20 : 30)

            if let selectedPoint {
                RuleMark(x: .value("Selected", selectedPoint.date))
                    .foregroundStyle(theme.secondaryForeground)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 2]))
                    .annotation(
                        position: .top,
                        spacing: 4,
                        overflowResolution: .init(x: .fit, y: .disabled)
                    ) {
                        selectionAnnotation(for: selectedPoint)
                    }
            }
        }
        .chartXSelection(value: $selectedDate)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: compact ? 4 : 6)) { _ in
                AxisValueLabel(format: xAxisFormat)
                AxisGridLine()
            }
        }
        .chartYAxis {
            AxisMarks { value in
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(v.formatted(.number.precision(.fractionLength(1))))
                    }
                }
                AxisGridLine()
            }
        }
        .accessibilityLabel(String(localized: "体重变化趋势图", comment: "Weight chart a11y"))
        .accessibilityValue(chartAccessibilityValue)
    }

    private func selectionAnnotation(for point: WeightDataPoint) -> some View {
        VStack(spacing: 2) {
            Text(formattedWeight(point.weight))
                .font(.caption.bold())
            Text(weightUnit.rawValue)
                .font(.caption2)
                .foregroundStyle(theme.secondaryForeground)
            Text(point.date.formatted(.dateTime.month().day()))
                .font(.caption2)
                .foregroundStyle(theme.secondaryForeground)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(theme.neutrals.card)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(theme.neutrals.border, lineWidth: 1)
        )
        .accessibilityLabel(
            String(localized: "体重 \(formattedWeight(point.weight)) \(weightUnit.a11yName)，\(point.date.formatted(.dateTime.month().day()))", comment: "Selected weight a11y")
        )
    }

    private var xAxisFormat: Date.FormatStyle {
        switch range {
        case .day:
            .dateTime.hour()
        case .week:
            .dateTime.weekday(.abbreviated)
        case .month:
            .dateTime.month(.abbreviated).day()
        case .year:
            .dateTime.month(.abbreviated)
        }
    }

    private var chartAccessibilityValue: String {
        if let selectedPoint {
            let time = selectedPoint.date.formatted(.dateTime.month().day())
            return String(localized: "选中体重 \(formattedWeight(selectedPoint.weight)) \(weightUnit.a11yName)，\(time)", comment: "Selected weight chart a11y")
        }
        guard !dataPoints.isEmpty else {
            return String(localized: "无数据", comment: "No data a11y")
        }
        if let latest = dataPoints.last {
            return String(localized: "最新体重 \(formattedWeight(latest.weight)) \(weightUnit.a11yName)", comment: "Chart weight a11y")
        }
        return ""
    }
}

// MARK: - Body Weight Detail View

struct BodyWeightDetailView: View {
    @State private var selectedRange: TimeRange = .week
    @State private var dataPoints: [WeightDataPoint] = []
    @State private var trendPoints: [WeightDataPoint] = []
    @State private var statistics: WeightStatistics = WeightStatistics(latest: nil, change: nil, max: nil, min: nil)
    @State private var isLoading = true
    @State private var fetchError: (any Error)?

    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .kg
    @Environment(\.healthDataCache) private var cache
    @Environment(\.theme) private var theme
    private let logger = Logger(subsystem: "com.vitalstride", category: "BodyWeightDetail")

    private func displayWeight(_ kgValue: Double) -> Double {
        weightUnit == .lb ? kgValue * 2.20462 : kgValue
    }

    private func formatted(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }

    var body: some View {
        List {
            Section {
                Picker(selection: $selectedRange) {
                    ForEach(TimeRange.allCases) { range in
                        Text(range.localizedLabel).tag(range)
                    }
                } label: {
                    Text("时间范围", comment: "Time range picker label")
                }
                .pickerStyle(.segmented)
                .accessibilityLabel(String(localized: "选择时间范围", comment: "Time range picker a11y"))
            }
            .listRowBackground(Color.clear)

            if isLoading {
                Section {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .frame(height: 200)
                }
                .listRowBackground(Color.clear)
            } else if fetchError != nil {
                Section {
                    VStack(spacing: 4) {
                        Image(systemName: "scalemass")
                            .font(.title3)
                            .foregroundStyle(theme.secondaryForeground)
                        Text(String(localized: "无法加载体重数据", comment: "Body weight load error"))
                            .font(.caption)
                            .foregroundStyle(theme.secondaryForeground)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 200)
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    BodyWeightChartView(
                        dataPoints: dataPoints,
                        trendPoints: trendPoints,
                        range: selectedRange,
                        compact: false
                    )
                    .frame(height: 250)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)

                Section {
                    if let latest = statistics.latest {
                        detailStatRow(
                            label: String(localized: "最新", comment: "Latest"),
                            value: formatted(displayWeight(latest)),
                            image: "scalemass"
                        )
                    }
                    if let change = statistics.change {
                        detailStatRow(
                            label: String(localized: "变化", comment: "Change"),
                            value: (change >= 0 ? "+" : "") + formatted(displayWeight(change)),
                            image: change >= 0 ? "arrow.up" : "arrow.down"
                        )
                    }
                    if let maxVal = statistics.max {
                        detailStatRow(
                            label: String(localized: "最高", comment: "Maximum"),
                            value: formatted(displayWeight(maxVal)),
                            image: "arrow.up"
                        )
                    }
                    if let minVal = statistics.min {
                        detailStatRow(
                            label: String(localized: "最低", comment: "Minimum"),
                            value: formatted(displayWeight(minVal)),
                            image: "arrow.down"
                        )
                    }
                }

                Section {
                    NavigationLink { StepsBodyRecoveryView() } label: {
                        Label(String(localized: "steps_body_entry", defaultValue: "Steps / NEAT × Body Recovery", comment: "Steps body entry"), systemImage: "figure.walk.motion")
                            .frame(maxWidth: .infinity, minHeight: Space.minTapTarget, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                }

                AIDataAnalysisSection(sampleType: .bodyMass)
                PlatformHealthDetailActionButton(
                    title: String(localized: "four_layer_health_detail", defaultValue: "View details in Apple Health ↗", comment: "Open weight details in Apple Health"),
                    trend: dataPoints.map(\.weight)
                )
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #endif
        .navigationTitle(String(localized: "体重", comment: "Body weight detail title"))
        .task(id: selectedRange) {
            await loadData()
        }
        .onAppear {
            logger.info("detail_opened range=\(selectedRange.rawValue)")
        }
    }

    private func detailStatRow(label: String, value: String, image: String) -> some View {
        HStack {
            Label(label, systemImage: image)
            Spacer()
            Text("\(value) \(weightUnit.rawValue)")
                .foregroundStyle(theme.secondaryForeground)
        }
        .accessibilityElement(children: .combine)
    }

    private func loadData() async {
        isLoading = true
        fetchError = nil

        let interval = selectedRange.dateInterval()

        do {
            let queryInterval = WeightAnalyzer.warmupInterval(for: interval)
            let rawPoints = try await cache.data(for: .bodyMass, in: queryInterval)
            guard !Task.isCancelled else { return }

            let points = WeightAnalyzer.extractWeightPoints(from: rawPoints, in: interval)
            let warmupPoints = WeightAnalyzer.extractWeightPoints(from: rawPoints, in: queryInterval)
            let trend = WeightAnalyzer.movingAverage(of: warmupPoints, displayInterval: interval)
            let stats = WeightAnalyzer.computeStatistics(from: points)

            dataPoints = points
            trendPoints = trend
            statistics = stats
        } catch {
            guard !Task.isCancelled else { return }
            logger.error("loadData failed: \(error.localizedDescription)")
            fetchError = error
            dataPoints = []
            trendPoints = []
            statistics = WeightStatistics(latest: nil, change: nil, max: nil, min: nil)
        }

        isLoading = false
    }
}

#Preview("BodyWeightSection") {
    NavigationStack {
        ScrollView {
            BodyWeightSection(range: .month)
                .padding()
        }
    }
    .designThemePreview()
}
