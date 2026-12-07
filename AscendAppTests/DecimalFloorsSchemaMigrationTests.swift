import Foundation
import SwiftData
import Testing

@testable import AscendApp

/// Proves decimal floors reach an existing store without costing a climber a single floor.
///
/// Every test seeds a real on-disk store through `AscendSchemaV7` - the whole-number shape every
/// build before decimal floors wrote - and reopens it under the live schema with the real plan. A
/// store the current build just created already has the new columns, so it proves nothing about
/// the stores on climbers' phones.
@MainActor
@Suite(.serialized)
struct DecimalFloorsSchemaMigrationTests {
    private static let sessionStart = Date(timeIntervalSince1970: 1_760_000_000)

    @Test
    func theLiveSchemaIsTheOneTheStageEndsAt() {
        #expect(AscendLocalStore.currentSchema is AscendSchemaV8.Type)
        #expect(AscendMigrationPlan.schemas.last is AscendSchemaV8.Type)
        #expect(AscendMigrationPlan.stages.count == AscendMigrationPlan.schemas.count - 1)
    }

    @Test
    func everyClimbKeepsTheWholeFloorsItWasSavedWith() throws {
        let storeURL = Self.makeStoreURL()
        let liveID = UUID()
        let typedID = UUID()

        try Self.seedPreviousStore(at: storeURL) { context in
            let live = AscendSchemaV7.Workout(
                id: liveID, name: "Empire State", date: Self.sessionStart, duration: 2_347,
                steps: 3_042, floors: 190, source: .headphoneMotion
            )
            live.notes = "Felt strong"
            context.insert(live)
            context.insert(
                AscendSchemaV7.Workout(
                    id: typedID, name: "Stair Stepper", date: Self.sessionStart.addingTimeInterval(86_400),
                    duration: 1_800, steps: 192, floors: 12, source: .manual, leaderboardStatus: .eligible
                )
            )
        }

        let context = try Self.openMigratedStore(at: storeURL)
        let climbs = try context.fetch(FetchDescriptor<Workout>())
        let byID = Dictionary(uniqueKeysWithValues: climbs.map { ($0.id, $0) })

        #expect(climbs.count == 2)
        #expect(byID[liveID]?.floors == 190)
        #expect(byID[liveID]?.wholeFloors == 190)
        #expect(byID[liveID]?.exactFloors == nil, "nothing is rewritten on the way through")
        #expect(byID[liveID]?.steps == 3_042)
        #expect(byID[liveID]?.notes == "Felt strong")
        #expect(byID[liveID]?.source == .headphoneMotion)
        #expect(byID[typedID]?.floors == 12)
        #expect(byID[typedID]?.source == .manual)
    }

    @Test
    func aMigratedClimbTakesDecimalFloorsAndAFloorsQueryStillRuns() throws {
        let storeURL = Self.makeStoreURL()
        let id = UUID()
        try Self.seedPreviousStore(at: storeURL) { context in
            context.insert(
                AscendSchemaV7.Workout(
                    id: id, name: "Old", date: Self.sessionStart, duration: 300,
                    steps: 200, floors: 13, source: .manual
                )
            )
        }

        try autoreleasepool {
            let context = try Self.openMigratedStore(at: storeURL)
            let climb = try #require(try context.fetch(FetchDescriptor<Workout>()).first)
            climb.floors = 12.5
            context.insert(Workout(duration: 60, steps: 8, floors: 0.5, source: .manual))
            try context.save()
        }

        let reopened = try Self.openMigratedStore(at: storeURL)
        let decimal = try reopened.fetch(
            FetchDescriptor<Workout>(predicate: #Predicate { $0.exactFloors != nil })
        )
        #expect(decimal.count == 2)
        let migrated = try #require(decimal.first { $0.id == id })
        #expect(migrated.floors == 12.5)
        #expect(migrated.wholeFloors == 13)

        var descriptor = FetchDescriptor<Workout>()
        descriptor.propertiesToFetch = [\.id, \.steps, \.wholeFloors, \.exactFloors]
        let floors = try reopened.fetch(descriptor).map(\.floors).sorted()
        #expect(floors == [0.5, 12.5])
    }

    @Test
    func theBoardCacheKeepsItsTotalsAndLosesOnlyTheVestigialColumns() throws {
        let storeURL = Self.makeStoreURL()
        try Self.seedPreviousStore(at: storeURL) { context in
            context.insert(
                AscendSchemaV7.LeaderboardStats(
                    userId: "climber-1", timeFrame: "weekly", periodIdentifier: "2026-W41",
                    periodStartAt: Self.sessionStart, schemaVersion: 4, totalSteps: 3_042, totalFloors: 190
                )
            )
        }

        let context = try Self.openMigratedStore(at: storeURL)
        let stats = try context.fetch(FetchDescriptor<LeaderboardStats>())
        #expect(stats.count == 1)
        #expect(stats.first?.totalFloors == 190)
        #expect(stats.first?.totalSteps == 3_042)
        // Rows cached under the whole-number version are rebuilt the next time their board is read.
        #expect(stats.first?.schemaVersion != LeaderboardStats.currentSchemaVersion)

        stats.first?.totalFloors = 190.5
        try context.save()
        #expect(try context.fetch(FetchDescriptor<LeaderboardStats>()).first?.totalFloors == 190.5)
    }

    @Test
    func aStoreTwoVersionsBackStillReachesDecimalFloors() throws {
        let storeURL = Self.makeStoreURL()
        let id = UUID()
        try autoreleasepool {
            let schema = Schema(versionedSchema: AscendSchemaV5.self)
            let container = try ModelContainer(
                for: schema,
                configurations: ModelConfiguration(schema: schema, url: storeURL)
            )
            let context = ModelContext(container)
            context.insert(
                AscendSchemaV5.Workout(
                    id: id, name: "Older", date: Self.sessionStart, duration: 1_200,
                    steps: 2_000, floors: 125, source: .headphoneMotion
                )
            )
            try context.save()
        }

        let context = try Self.openMigratedStore(at: storeURL)
        let climb = try #require(try context.fetch(FetchDescriptor<Workout>()).first)
        #expect(climb.id == id)
        #expect(climb.floors == 125)
        #expect(climb.leaderboardStatus == .eligible)
    }

    @Test
    func aStoreWithNoClimbsStillOpens() throws {
        let storeURL = Self.makeStoreURL()
        try Self.seedPreviousStore(at: storeURL) { _ in }

        let context = try Self.openMigratedStore(at: storeURL)
        #expect(try context.fetchCount(FetchDescriptor<Workout>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<LeaderboardStats>()) == 0)
    }

    // MARK: - Helpers

    private static func makeStoreURL() -> URL {
        let directory = URL.temporaryDirectory.appending(path: "ascend-decimal-floors-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appending(path: "migration.store")
    }

    /// Writes a store in the shape the previous build left behind, then lets the container go. Two
    /// live containers on one file fight, so the seeding one never outlives this call.
    private static func seedPreviousStore(
        at url: URL,
        _ seed: (ModelContext) throws -> Void
    ) throws {
        try autoreleasepool {
            let schema = Schema(versionedSchema: AscendSchemaV7.self)
            let container = try ModelContainer(
                for: schema,
                configurations: ModelConfiguration(schema: schema, url: url)
            )
            let context = ModelContext(container)
            try seed(context)
            try context.save()
        }
    }

    private static func openMigratedStore(at url: URL) throws -> ModelContext {
        let schema = Schema(versionedSchema: AscendLocalStore.currentSchema)
        return ModelContext(
            try ModelContainer(
                for: schema,
                migrationPlan: AscendMigrationPlan.self,
                configurations: ModelConfiguration(schema: schema, url: url)
            )
        )
    }
}
