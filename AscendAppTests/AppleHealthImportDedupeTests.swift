import Foundation
import SwiftData
import Testing
@testable import AscendApp

/// One session, one climb, through the import service: twins in Health, climbs already stored,
/// the history screens' totals, and what a large import costs.
@MainActor
@Suite(.serialized)
struct AppleHealthImportDedupeTests {
    private func twin(of workout: HealthWorkoutSnapshot, offset: TimeInterval = 0.301, in harness: AppleHealthImportHarness) -> HealthWorkoutSnapshot {
        let twin = HealthWorkoutSnapshot(
            uuid: UUID(),
            startDate: workout.startDate.addingTimeInterval(offset),
            endDate: workout.endDate.addingTimeInterval(offset),
            duration: workout.duration,
            steps: workout.steps,
            sourceName: "Second App",
            activityTypeRawValue: workout.activityTypeRawValue,
            sourceBundleIdentifier: "com.example.second"
        )
        harness.reader.workouts.append(twin)
        return twin
    }

    private func store(_ source: WorkoutSource, at start: Date, minutes: Double, steps: Int, in harness: AppleHealthImportHarness) throws {
        harness.context.insert(Workout(
            name: "Stored", date: start, duration: minutes * 60, steps: steps,
            floors: Workout.stepsToFloors(steps), source: source
        ))
        try harness.context.save()
    }

    @Test
    func twoRecordsOfOneSessionImportAsOneClimb() async throws {
        let harness = try AppleHealthImportHarness()
        let first = harness.addWorkout(daysAgo: 2, steps: 3_173, minutes: 53)
        let second = twin(of: first, in: harness)

        await harness.service.syncNow()

        #expect(try harness.climbs().count == 1)
        let states = [try harness.record(first)?.state, try harness.record(second)?.state]
        #expect(states.filter { $0 == .imported }.count == 1)
        #expect(states.filter { $0 == .overlapsLiveClimb }.count == 1)
        #expect(harness.skipReporter.skips.map(\.reason) == [.duplicateSession])
    }

    @Test
    func aTwinArrivingAfterTheImportIsNeverASecondClimb() async throws {
        let harness = try AppleHealthImportHarness()
        let first = harness.addWorkout(daysAgo: 2)
        await harness.service.syncNow()

        let late = twin(of: first, in: harness)
        await harness.service.syncNow()

        #expect(try harness.climbs().count == 1)
        #expect(try harness.record(late)?.state == .overlapsLiveClimb)
    }

    @Test
    func aWorkoutTheClimberAlreadyTypedIsNotImported() async throws {
        let harness = try AppleHealthImportHarness()
        let workout = harness.addWorkout(daysAgo: 2, minutes: 30)
        try store(.manual, at: workout.startDate.addingTimeInterval(300), minutes: 30, steps: 2_900, in: harness)

        await harness.service.syncNow()

        #expect(try harness.climbs().map(\.source) == [.manual])
        #expect(try harness.record(workout)?.state == .overlapsLiveClimb)
        #expect(harness.skipReporter.skips.map(\.reason) == [.duplicateSession])
    }

    @Test
    func backToBackWorkoutsAreBothClimbs() async throws {
        let harness = try AppleHealthImportHarness()
        let first = harness.addWorkout(daysAgo: 2, minutes: 30)
        _ = twin(of: first, offset: first.duration - 30, in: harness)

        await harness.service.syncNow()

        #expect(try harness.climbs().count == 2)
    }

    @Test
    func theImportsScreenImportsOneOfATwinWaiting() async throws {
        let harness = try AppleHealthImportHarness()
        await harness.service.setAutoImportEnabled(false)
        let first = harness.addWorkout(daysAgo: 2)
        let second = twin(of: first, in: harness)
        await harness.service.syncNow()
        #expect(try harness.climbs().isEmpty)

        let batch = await harness.service.importRecords(withUUIDs: [first.uuid.uuidString, second.uuid.uuidString])

        #expect(batch.count == 1)
        #expect(try harness.climbs().count == 1)
    }

    @Test
    func theHistoryTotalCountsASessionOnce() async throws {
        let harness = try AppleHealthImportHarness()
        let first = harness.addWorkout(daysAgo: 90, steps: 2_000)
        _ = twin(of: first, in: harness)
        harness.addWorkout(daysAgo: 80, steps: 1_000)

        let history = try await HealthHistory.load(using: harness.reader)
        let older = await harness.service.olderWorkouts()

        #expect(history.workouts.count == 2)
        #expect(older?.count == 2)
    }

    @Test
    func aThousandAndMoreWorkoutsImportWithOneHealthReadOfThem() async throws {
        let harness = try AppleHealthImportHarness()
        // 1,200 sessions half an hour apart, every one saved twice: 2,400 Health workouts, half of them
        // without steps of their own, all since the climber joined.
        for index in 0..<1_200 {
            let steps: Int? = index.isMultiple(of: 2) ? 1_500 : nil
            let workout = harness.addWorkout(
                daysAgo: Double(index + 1) / 48, steps: steps, minutes: 20, windowSteps: steps == nil ? 1_500 : nil
            )
            let copy = twin(of: workout, in: harness)
            harness.reader.windowSteps[copy.startDate] = steps == nil ? 1_500 : nil
        }

        let clock = ContinuousClock()
        let began = clock.now
        await harness.service.syncNow()
        let spent = clock.now - began
        await harness.service.drainInFlightWork()

        #expect(try harness.climbs().count == 1_200)
        #expect(harness.reader.snapshotQueries == 1, "one fresh read for the whole batch")
        #expect(harness.reader.windowReads.count == 2_400, "each stepless workout is read once at discovery and once at import")
        #expect(harness.reader.mostWindowReadsInFlight <= HealthWorkoutStepRule.concurrentWindowReads)
        print("BULK IMPORT: 2400 Health workouts -> 1200 climbs in \(spent)")

        let again = clock.now
        await harness.service.syncNow()
        print("BULK IMPORT: a pass with nothing new in \(clock.now - again)")
        #expect(try harness.climbs().count == 1_200)
    }
}
