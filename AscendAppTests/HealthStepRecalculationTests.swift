import Foundation
import SwiftData
import Testing
@testable import AscendApp

/// The one-time recalculation of climbs imported before the clipped step read: when it lowers a
/// count, and every way it leaves one alone.
@MainActor
@Suite(.serialized)
struct HealthStepRecalculationTests {
    typealias Policy = HealthStepRecalculationPolicy

    private static let start = Date(timeIntervalSince1970: 1_780_000_000)

    private static func climb(
        steps: Int = 4_000,
        floors: Double? = nil,
        duration: TimeInterval = 2_700,
        imported: Int? = 4_000
    ) -> Policy.Climb {
        .init(start: start, duration: duration, steps: steps, floors: floors ?? Workout.stepsToFloors(steps), importedSteps: imported)
    }

    private static func reading(
        found: Bool = true,
        ownSteps: Int? = nil,
        startOffset: TimeInterval = 0,
        duration: TimeInterval = 2_700,
        whole: Int? = 4_000,
        corrected: Int? = 3_000
    ) -> Policy.Reading {
        .init(
            workout: found ? HealthWorkoutSnapshot(
                uuid: UUID(), startDate: start.addingTimeInterval(startOffset),
                endDate: start.addingTimeInterval(startOffset + duration), duration: duration, steps: ownSteps
            ) : nil,
            wholeSampleSteps: whole,
            correctedSteps: corrected
        )
    }

    // MARK: - The rule

    @Test
    func aMateriallyLowerCorrectedReadReplacesTheCount() {
        #expect(Policy.decision(climb: Self.climb(), reading: Self.reading()) == .correct(steps: 3_000))
    }

    @Test
    func anImpossiblePaceOnAShortClimbComesDownHard() {
        // 219 steps a minute over 2.7 minutes, of which the workout itself held 240 steps.
        let climb = Self.climb(steps: 591, duration: 162, imported: 591)

        #expect(Policy.decision(climb: climb, reading: Self.reading(duration: 162, whole: 591, corrected: 240))
            == .correct(steps: 240))
    }

    @Test
    func healthNoLongerHoldingTheWorkoutIsAskedAgain() {
        #expect(Policy.decision(climb: Self.climb(), reading: Self.reading(found: false)) == .retry(.workoutNotFound))
    }

    @Test(arguments: [(nil, 3_000), (4_000, nil), (0, 3_000), (4_000, 0)] as [(Int?, Int?)])
    func anEmptyReadChangesNothing(whole: Int?, corrected: Int?) {
        #expect(Policy.decision(climb: Self.climb(), reading: Self.reading(whole: whole, corrected: corrected))
            == .retry(.emptyRead))
    }

    @Test
    func healthHoldingLessThanWasImportedProvesNothing() {
        #expect(Policy.decision(climb: Self.climb(), reading: Self.reading(whole: 3_900))
            == .retry(.healthDataChanged))
    }

    @Test
    func aClimbWhoseTimingWasEditedIsLeftAlone() {
        #expect(Policy.decision(climb: Self.climb(), reading: Self.reading(startOffset: 120)) == .keep(.timingChanged))
        #expect(Policy.decision(climb: Self.climb(), reading: Self.reading(duration: 2_000)) == .keep(.timingChanged))
    }

    @Test
    func aWorkoutWithItsOwnStepsIsLeftAlone() {
        #expect(Policy.decision(climb: Self.climb(), reading: Self.reading(ownSteps: 4_000)) == .keep(.workoutOwnSteps))
    }

    @Test
    func aCountTheClimberChangedIsTheirs() {
        // Neither what the ledger imported nor what the old read yields.
        #expect(Policy.decision(climb: Self.climb(steps: 3_800), reading: Self.reading()) == .keep(.edited))
        // Floors that no longer follow the steps were typed in.
        #expect(Policy.decision(climb: Self.climb(floors: 10), reading: Self.reading()) == .keep(.edited))
    }

    @Test
    func eitherTheLedgerOrTheOldReadAttributesTheCount() {
        // A reinstall rebuilds the ledger; the old read still names the stored number.
        #expect(Policy.decision(climb: Self.climb(imported: nil), reading: Self.reading()) == .correct(steps: 3_000))
        // Samples that arrived since move the old read; the ledger still names the stored number.
        #expect(Policy.decision(climb: Self.climb(), reading: Self.reading(whole: 4_400)) == .correct(steps: 3_000))
    }

    @Test
    func aCountIsNeverRaised() {
        #expect(Policy.decision(climb: Self.climb(), reading: Self.reading(whole: 6_000, corrected: 5_000)) == .keep(.notLower))
        #expect(Policy.decision(climb: Self.climb(), reading: Self.reading(corrected: 4_000)) == .keep(.notLower))
    }

    @Test(arguments: [(4_000, 3_801, false), (4_000, 3_800, true), (600, 551, false), (600, 550, true)])
    func onlyAMaterialDropChangesACount(stored: Int, corrected: Int, changes: Bool) {
        let decision = Policy.decision(
            climb: Self.climb(steps: stored, imported: stored),
            reading: Self.reading(whole: stored, corrected: corrected)
        )

        #expect(decision == (changes ? .correct(steps: corrected) : .keep(.immaterial)))
    }

    @Test
    func aCorrectedReadNoClimbCouldHoldIsNotWritten() {
        #expect(Policy.decision(climb: Self.climb(), reading: Self.reading(whole: 4_000, corrected: 200_000))
            == .keep(.correctedUnusable))
    }

    @Test
    func aClimbWithNoStoredStepsIsLeftAlone() {
        #expect(Policy.decision(climb: Self.climb(steps: 0, imported: nil), reading: Self.reading()) == .keep(.noStoredSteps))
    }

    // MARK: - Through the service

    /// A climb as the pre-fix import left it: whole-sample steps, no provenance, and the Health
    /// workout still there with a clipped read that says less.
    @discardableResult
    private func preFixImport(
        daysAgo: Double,
        stored: Int = 4_000,
        corrected: Int? = 3_000,
        in harness: AppleHealthImportHarness
    ) throws -> (workout: HealthWorkoutSnapshot, climb: Workout) {
        let workout = harness.addWorkout(daysAgo: daysAgo, steps: nil, minutes: 45, windowSteps: corrected)
        harness.reader.wholeSampleSteps[workout.startDate] = stored
        let climb = Workout(
            name: HealthImportedClimb.workoutName, date: workout.startDate, duration: workout.duration,
            steps: stored, floors: Workout.stepsToFloors(stored), source: .appleHealth,
            healthKitUUID: workout.uuid.uuidString
        )
        harness.context.insert(climb)
        let record = HealthWorkoutRecord(snapshot: workout.withSteps(stored))
        record.state = .imported
        record.importedWorkoutID = climb.id
        harness.context.insert(record)
        try harness.context.save()
        // The pass met this workout long ago, so every read after this is the recalculation's.
        harness.settings.setAnchorData(Data(String(harness.reader.workouts.count).utf8), for: AppleHealthImportHarness.userID)
        return (workout, climb)
    }

    private func launch(_ service: AppleHealthImportService) async {
        await service.syncNow()
        await service.drainInFlightWork()
    }

    @Test
    func anOvercountedImportIsLoweredOnceAndCanBePutBack() async throws {
        let harness = try AppleHealthImportHarness(featureFlags: .stepRecalculationRolledOut())
        let (workout, climb) = try preFixImport(daysAgo: 5, in: harness)

        await launch(harness.service)

        #expect(climb.steps == 3_000)
        #expect(climb.floors == Workout.stepsToFloors(3_000))
        #expect(climb.remoteSyncStatus == .pendingUpsert)
        #expect(try harness.record(workout)?.steps == 3_000)
        let provenance = try #require(HealthImportProvenance.decode(from: climb.sourceMetadata))
        #expect(provenance.stepRead == "window")
        #expect(provenance.recalculation?.previousSteps == 4_000)
        #expect(provenance.recalculation?.previousFloors == Workout.stepsToFloors(4_000))
        #expect(harness.state.recalculated.count == 1)
        #expect(harness.state.recalculated.first?.updates.map(\.before.steps) == [4_000])
        #expect(harness.state.recalculated.first?.updates.map(\.after.steps) == [3_000])

        // A later launch, with Health now saying less still, asks nothing.
        harness.reader.windowSteps[workout.startDate] = 1_000
        let reads = harness.reader.windowReads.count
        await launch(harness.relaunchedService())

        #expect(climb.steps == 3_000)
        #expect(harness.reader.windowReads.count == reads)
        #expect(harness.settings.stepRecalculationProgress(for: AppleHealthImportHarness.userID).isComplete)
    }

    @Test
    func aDryRunReadsAndWritesNothing() async throws {
        let harness = try AppleHealthImportHarness(featureFlags: .stepRecalculationRolledOut(), recalculationIsDryRun: true)
        let (workout, climb) = try preFixImport(daysAgo: 5, in: harness)

        await launch(harness.service)

        #expect(harness.reader.windowReads.count == 1, "it did ask")
        #expect(climb.steps == 4_000)
        #expect(climb.sourceMetadata == nil)
        #expect(try harness.record(workout)?.steps == 4_000)
        #expect(harness.state.recalculated.isEmpty)
        #expect(harness.settings.stepRecalculationProgress(for: AppleHealthImportHarness.userID) == .init())
    }

    @Test
    func theRolloutShipsOffAndChangesNothingUntilItIsTurnedOn() async throws {
        let store = RemoteFeatureFlagStore()
        let harness = try AppleHealthImportHarness(featureFlags: store)
        let (_, climb) = try preFixImport(daysAgo: 5, in: harness)

        await launch(harness.service)

        #expect(climb.steps == 4_000)
        #expect(harness.reader.windowReads.isEmpty)
        #expect(harness.reader.snapshotQueries == 0)
        #expect(harness.settings.stepRecalculationProgress(for: AppleHealthImportHarness.userID) == .init())

        store.apply(.resolving(remoteValues: [RemoteFeatureFlag.appleHealthStepRecalculation.key: true]))
        await launch(harness.relaunchedService())

        #expect(climb.steps == 3_000)
    }

    @Test
    func nothingRunsBeforeTheCloudClimbsAreBack() async throws {
        let harness = try AppleHealthImportHarness(featureFlags: .stepRecalculationRolledOut())
        let (_, climb) = try preFixImport(daysAgo: 5, in: harness)
        harness.service.cancelInFlightWork()

        await launch(harness.service)

        #expect(climb.steps == 4_000)
        #expect(harness.reader.windowReads.isEmpty)
    }

    @Test
    func eachLaunchAsksAboutABoundedNumberOfClimbs() async throws {
        let harness = try AppleHealthImportHarness(featureFlags: .stepRecalculationRolledOut())
        let limit = Policy.maximumClimbsPerLaunch
        for index in 0..<(limit + 7) {
            try preFixImport(daysAgo: Double(index + 1) / 4, in: harness)
        }

        await launch(harness.service)
        #expect(try harness.climbs().filter { $0.steps == 3_000 }.count == limit)
        #expect(harness.reader.snapshotQueries == 1)

        // Entering Home again in the same launch asks nothing more.
        await launch(harness.service)
        #expect(try harness.climbs().filter { $0.steps == 3_000 }.count == limit)

        await launch(harness.relaunchedService())
        #expect(try harness.climbs().filter { $0.steps == 3_000 }.count == limit + 7)
    }

    @Test
    func aWorkoutGoneFromHealthIsAskedDailyAndThenKeptForGood() async throws {
        let harness = try AppleHealthImportHarness(featureFlags: .stepRecalculationRolledOut())
        let (workout, climb) = try preFixImport(daysAgo: 5, in: harness)
        harness.reader.workouts.removeAll { $0.uuid == workout.uuid }

        await launch(harness.service)
        #expect(harness.reader.snapshotQueries == 1)

        harness.clock = harness.referenceNow.addingTimeInterval(3_600)
        await launch(harness.relaunchedService())
        #expect(harness.reader.snapshotQueries == 1, "not due yet")

        harness.clock = harness.referenceNow.addingTimeInterval(Policy.retryHorizon + 60)
        await launch(harness.relaunchedService())
        #expect(harness.reader.snapshotQueries == 2)
        #expect(climb.steps == 4_000)
        #expect(harness.settings.stepRecalculationProgress(for: AppleHealthImportHarness.userID).finished == [climb.id])
    }

    @Test
    func aFailedReadSaysNothingAboutTheClimb() async throws {
        let harness = try AppleHealthImportHarness(featureFlags: .stepRecalculationRolledOut())
        let (_, climb) = try preFixImport(daysAgo: 5, in: harness)
        harness.reader.wholeSampleReadError = CocoaError(.fileReadUnknown)

        await launch(harness.service)
        #expect(climb.steps == 4_000)
        let deferral = harness.settings.stepRecalculationProgress(for: AppleHealthImportHarness.userID).deferred[climb.id]
        #expect(deferral?.since == nil, "a failure does not count toward giving up")

        harness.reader.wholeSampleReadError = nil
        harness.clock = harness.referenceNow.addingTimeInterval(Policy.readFailureRetryInterval + 1)
        await launch(harness.relaunchedService())
        #expect(climb.steps == 3_000)
    }

    @Test
    func typedLiveAndAlreadyReadClimbsAreNeverAsked() async throws {
        let harness = try AppleHealthImportHarness(featureFlags: .stepRecalculationRolledOut())
        for source in [WorkoutSource.manual, .headphoneMotion] {
            harness.context.insert(Workout(
                name: "Other", date: harness.referenceNow.addingTimeInterval(-86_400), duration: 1_800,
                steps: 2_000, floors: Workout.stepsToFloors(2_000), source: source
            ))
        }
        let (_, read) = try preFixImport(daysAgo: 5, in: harness)
        read.sourceMetadata = HealthImportProvenance(stepRead: .window).sourceMetadata
        try harness.context.save()

        await launch(harness.service)

        #expect(harness.reader.windowReads.isEmpty)
        #expect(try harness.climbs().map(\.steps).sorted() == [2_000, 2_000, 4_000])
    }
}
