import Foundation
import Testing
@testable import AscendApp

/// What the corrected Health read is made of: the time a workout was running, the samples one app
/// wrote twice, and what an imported climb remembers about both. HealthKit's own clipping cannot be
/// faked and is checked against a simulator's Health database (`docs/apple-health-import.md`).
struct HealthImportReadRuleTests {
    private static let start = Date(timeIntervalSince1970: 1_780_000_000)

    private static func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private static func span(_ from: TimeInterval, _ to: TimeInterval) -> DateInterval {
        DateInterval(start: at(from), end: at(to))
    }

    private static func event(_ kind: HealthWorkoutActiveTime.Event.Kind, _ seconds: TimeInterval) -> HealthWorkoutActiveTime.Event {
        .init(kind: kind, date: at(seconds))
    }

    // MARK: - Running time

    @Test
    func aWorkoutWithNoPausesIsItsWholeWindow() {
        let segments = HealthWorkoutActiveTime.segments(start: Self.at(0), end: Self.at(2700), duration: 2700, events: [])

        #expect(segments == [Self.span(0, 2700)])
    }

    @Test
    func pausedTimeIsCutOut() {
        let segments = HealthWorkoutActiveTime.segments(
            start: Self.at(0), end: Self.at(2700), duration: 1800,
            events: [Self.event(.resume, 1800), Self.event(.pause, 900)]
        )

        #expect(segments == [Self.span(0, 900), Self.span(1800, 2700)])
    }

    @Test
    func aPauseNeverResumedRunsToTheEnd() {
        let segments = HealthWorkoutActiveTime.segments(
            start: Self.at(0), end: Self.at(2700), duration: 1800,
            events: [Self.event(.pause, 1800)]
        )

        #expect(segments == [Self.span(0, 1800)])
    }

    @Test
    func motionPausesCountWhenTheDurationLeftThemOut() {
        let events = [
            Self.event(.pause, 600), Self.event(.resume, 900),
            Self.event(.motionPaused, 1200), Self.event(.motionResumed, 1500)
        ]

        #expect(HealthWorkoutActiveTime.segments(start: Self.at(0), end: Self.at(2700), duration: 2100, events: events)
            == [Self.span(0, 600), Self.span(900, 1200), Self.span(1500, 2700)])
        // The duration only left the manual pause out, so the motion pause is not one.
        #expect(HealthWorkoutActiveTime.segments(start: Self.at(0), end: Self.at(2700), duration: 2400, events: events)
            == [Self.span(0, 600), Self.span(900, 2700)])
    }

    @Test
    func eventsTheDurationCannotBeReconciledWithAreIgnored() {
        let segments = HealthWorkoutActiveTime.segments(
            start: Self.at(0), end: Self.at(2700), duration: 2700,
            events: [Self.event(.pause, 300), Self.event(.resume, 2400)]
        )

        #expect(segments == [Self.span(0, 2700)])
    }

    @Test
    func pausesAreClippedToTheWorkoutAndAWindowWithNoTimeHasNoSegments() {
        let segments = HealthWorkoutActiveTime.segments(
            start: Self.at(0), end: Self.at(2700), duration: 2400,
            events: [Self.event(.pause, -60), Self.event(.resume, 300)]
        )

        #expect(segments == [Self.span(300, 2700)])
        #expect(HealthWorkoutActiveTime.segments(start: Self.at(0), end: Self.at(0), duration: 0, events: []).isEmpty)
    }

    // MARK: - Samples written twice

    private static func sample(_ from: TimeInterval, _ to: TimeInterval, _ value: Double, source: String = "app") -> HealthQuantitySample {
        .init(source: source, start: at(from), end: at(to), value: value)
    }

    @Test
    func aSampleOneAppWroteTwiceCountsOnce() {
        let samples = [Self.sample(0, 300, 400), Self.sample(300, 600, 400)]

        #expect(HealthQuantitySample.deduplicatedTotal(of: samples + samples, within: Self.span(0, 600)) == 800)
    }

    @Test
    func healthsOwnSumStandsWithNoDuplicateOrWithSeveralSources() {
        let samples = [Self.sample(0, 300, 400), Self.sample(300, 600, 400)]
        let other = Self.sample(0, 300, 400, source: "other")

        #expect(HealthQuantitySample.deduplicatedTotal(of: samples, within: Self.span(0, 600)) == nil)
        #expect(HealthQuantitySample.deduplicatedTotal(of: samples + samples + [other], within: Self.span(0, 600)) == nil)
        #expect(HealthQuantitySample.deduplicatedTotal(of: [], within: Self.span(0, 600)) == nil)
    }

    @Test
    func aDeduplicatedSampleStillCountsOnlyItsShareOfTheWindow() {
        let long = Self.sample(-600, 600, 1_000)

        #expect(HealthQuantitySample.deduplicatedTotal(of: [long, long], within: Self.span(0, 600)) == 500)
        #expect(Self.sample(60, 60, 5).value(within: Self.span(0, 600)) == 5, "an instant inside counts whole")
        #expect(Self.sample(700, 700, 5).value(within: Self.span(0, 600)) == 0)
    }

    // MARK: - Provenance

    private static func snapshot(bundle: String?, name: String?, read: HealthStepRead?) -> HealthWorkoutSnapshot {
        HealthWorkoutSnapshot(
            uuid: UUID(), startDate: at(0), endDate: at(1800), steps: 2_000, stepRead: read,
            sourceName: name, sourceBundleIdentifier: bundle
        )
    }

    @Test
    func provenanceRoundTripsThroughTheClimbsMetadata() throws {
        var provenance = HealthImportProvenance(snapshot: Self.snapshot(bundle: "com.example.gym", name: "Gym App", read: .window))
        provenance.recalculation = .init(previousSteps: 5_000, previousFloors: 313, recalculatedAt: Self.at(0))

        let metadata = try #require(provenance.sourceMetadata)

        #expect(HealthImportProvenance.decode(from: metadata) == provenance)
        #expect(provenance.writerName == "Gym App")
        #expect(provenance.stepRead == "window")
        #expect(metadata.count < WorkoutRemoteSyncLimits.maximumSourceMetadataLength)
    }

    @Test
    func aWatchIsNeverNamedAfterItsOwner() {
        let provenance = HealthImportProvenance(snapshot: Self.snapshot(
            bundle: "com.apple.health.9A1B2C3D-0000-4444-8888-ABCDEFABCDEF", name: "Sam's Apple Watch", read: .workout
        ))

        #expect(provenance.writerBundleID == "com.apple.health")
        #expect(provenance.writerName == nil)
        #expect(provenance.sourceMetadata?.contains("Sam") == false)
    }

    @Test
    func metadataFromSomewhereElseIsNotProvenance() {
        #expect(HealthImportProvenance.decode(from: nil) == nil)
        #expect(HealthImportProvenance.decode(from: #"{"climbId":"x"}"#) == nil)
    }

    @Test @MainActor
    func anImportedClimbRemembersWhoWroteItAndWhichReadCountedIt() async throws {
        let harness = try AppleHealthImportHarness(featureFlags: .stepRecalculationRolledOut())
        let own = harness.addWorkout(daysAgo: 3, steps: 2_000, sourceBundleIdentifier: "com.example.gym")
        let windowed = harness.addWorkout(daysAgo: 2, steps: nil, windowSteps: 2_400)
        let doubled = harness.addWorkout(daysAgo: 1, steps: nil, windowSteps: 2_600)
        harness.reader.windowsWithDuplicates = [doubled.startDate]

        await harness.service.syncNow()
        await harness.service.drainInFlightWork()

        let climbs = try harness.climbs()
        func provenance(_ snapshot: HealthWorkoutSnapshot) -> HealthImportProvenance? {
            HealthImportProvenance.decode(from: climbs.first { $0.healthKitUUID == snapshot.uuid.uuidString }?.sourceMetadata)
        }
        #expect(provenance(own)?.stepRead == "workout")
        #expect(provenance(own)?.writerBundleID == "com.example.gym")
        #expect(provenance(own)?.writerName == "Test Watch")
        #expect(provenance(windowed)?.stepRead == "window")
        #expect(provenance(doubled)?.stepRead == "window_deduplicated")
        #expect(harness.state.recalculated.isEmpty, "a climb read with the clipped rule is never read again")
    }
}
