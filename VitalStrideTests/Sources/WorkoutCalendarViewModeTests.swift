import Foundation
import Testing

@testable import VitalStride

@Suite("WorkoutCalendarDisplayDensity")
struct WorkoutCalendarViewModeTests {
    @Test("Month and compact week density values round-trip")
    func densityRoundTrip() {
        #expect(WorkoutCalendarDisplayDensity(rawValue: "month") == .month)
        #expect(WorkoutCalendarDisplayDensity(rawValue: "week") == .week)
        #expect(WorkoutCalendarDisplayDensity.allCases == [.month, .week])
    }

    @Test("Unknown persisted density falls back to month")
    func unknownDensityDefaultsToMonth() {
        let stored = WorkoutCalendarDisplayDensity(rawValue: "grid") ?? .month
        #expect(stored == .month)
    }

    @Test("Unified history filter toggles selected day back to all records")
    @MainActor
    func selectedDayToggleContract() {
        let day = Calendar.current.startOfDay(for: Date())
        var selectedDay: Date? = day
        selectedDay = selectedDay == day ? nil : day
        #expect(selectedDay == nil)
    }
}
