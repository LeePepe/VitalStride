import Foundation
import SwiftData
import Testing
@testable import VitalModels

@Suite("UserInstinctEntry & Local Instinct Partition (AT-004)")
struct UserInstinctEntryTests {

    @Test("instinctModelTypes contains only UserInstinctEntry and is excluded from Training")
    func partitionIsolationContract() {
        let instinctNames = ModelContainerConfiguration.instinctModelTypes.map { String(describing: $0) }
        let trainingNames = ModelContainerConfiguration.trainingModelTypes.map { String(describing: $0) }
        let allNames = ModelContainerConfiguration.allModelTypes.map { String(describing: $0) }

        #expect(instinctNames == ["UserInstinctEntry"])
        #expect(!trainingNames.contains("UserInstinctEntry"))
        #expect(allNames.contains("UserInstinctEntry"))
    }

    @Test("makeTestContainer registers dedicated local Instinct configuration with cloudKitDatabase .none")
    func localInstinctConfigurationExists() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let instinctConfig = try #require(container.configurations.first { $0.name == "Instinct" })
        let trainingConfig = try #require(container.configurations.first { $0.name == "Training" })

        let instinctEntityNames = (instinctConfig.schema?.entities ?? []).map(\.name)
        let trainingEntityNames = (trainingConfig.schema?.entities ?? []).map(\.name)

        #expect(instinctEntityNames == ["UserInstinctEntry"])
        #expect(!trainingEntityNames.contains("UserInstinctEntry"))
        #expect(instinctConfig.cloudKitContainerIdentifier == nil)
    }

    @Test("UserInstinctEntry clamps statement length to 50 chars and finite confidence to 0...1")
    func sanitizationBounds() {
        let longStatement = String(repeating: "a", count: 80)
        let nanEntry = UserInstinctEntry(
            instinctID: "inst-nan",
            conflictKey: "exercise.squat",
            statement: longStatement,
            confidence: .nan
        )
        #expect(nanEntry.statement.count == 50)
        #expect(nanEntry.confidence == 0)

        let overEntry = UserInstinctEntry(
            instinctID: "inst-over",
            conflictKey: "exercise.squat",
            statement: "Keep knees safe",
            confidence: 2.5
        )
        #expect(overEntry.confidence == 1)
    }

    @Test("UserInstinctEntry supports CRUD, resetAnchorDate tombstone, and full revocation purge")
    func crudAndPurge() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let anchor = Date(timeIntervalSince1970: 1_750_000_000)

        let entry = UserInstinctEntry(
            instinctID: "inst-1",
            conflictKey: "swap.barbell-bench-press",
            statement: "Prefer dumbbell press over barbell bench",
            sourceRaw: "implicitObserved",
            statusRaw: "active",
            confidence: 0.75,
            createdAt: anchor.addingTimeInterval(-3600),
            updatedAt: anchor,
            expiresAt: anchor.addingTimeInterval(86_400 * 14),
            suppressedSessionIDsJSON: "[\"session-1\"]",
            resetAnchorDate: anchor,
            observationsJSON: "[]"
        )
        context.insert(entry)
        try context.save()

        let fetched = try context.fetch(FetchDescriptor<UserInstinctEntry>())
        #expect(fetched.count == 1)
        #expect(fetched[0].instinctID == "inst-1")
        #expect(fetched[0].resetAnchorDate == anchor)
        #expect(fetched[0].suppressedSessionIDsJSON == "[\"session-1\"]")

        for item in fetched {
            context.delete(item)
        }
        try context.save()

        let afterPurge = try context.fetch(FetchDescriptor<UserInstinctEntry>())
        #expect(afterPurge.isEmpty)
    }
}
