import Foundation
import Testing

@testable import AscendApp

/// The automatic plausibility check on a climb Ascend did not measure.
///
/// The boundaries are the product: a typed climb at exactly 220 steps a minute ranks, one step
/// more is saved and kept off the boards, and 300 is refused. The shared vector pins the same
/// cases against the server derivation and the Firestore rules, so the number the phone shows and
/// the number the board ranks on cannot drift apart.
struct ClimbPacePolicyTests {
    private struct Vector: Decodable {
        let leaderboardCeilingStepsPerMinute: Double
        let absurdStepsPerMinute: Double
        let liveSensorCeilingStepsPerMinute: Double
        let cases: [Case]

        struct Case: Decodable {
            let name: String
            let source: String
            let steps: Int
            let durationSeconds: Double
            let verdict: String
            let saveable: Bool
            let deviceLeaderboardStatus: String
            let serverCountsOnLeaderboards: Bool
        }
    }

    private static func vector() throws -> Vector {
        let repoRoot = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = repoRoot.appending(path: "SharedTestVectors/climb-pace-policy-vector.json")
        return try JSONDecoder().decode(Vector.self, from: Data(contentsOf: url))
    }

    private static func verdictName(_ verdict: ClimbPacePolicy.Verdict) -> String {
        switch verdict {
        case .withinCeiling: return "withinCeiling"
        case .aboveCeiling: return "aboveCeiling"
        case .absurd: return "absurd"
        }
    }

    @Test
    func theThresholdsMatchTheSharedVector() throws {
        let vector = try Self.vector()

        #expect(ClimbPacePolicy.leaderboardCeilingStepsPerMinute == vector.leaderboardCeilingStepsPerMinute)
        #expect(ClimbPacePolicy.absurdStepsPerMinute == vector.absurdStepsPerMinute)
        #expect(WorkoutPlausibilityPolicy.maximumAverageStepsPerMinute == vector.liveSensorCeilingStepsPerMinute)
    }

    @Test
    func everySharedVectorCaseGetsTheSameAnswerOnTheDevice() throws {
        let vector = try Self.vector()
        #expect(vector.cases.count >= 10, "the vector should carry every boundary")

        for testCase in vector.cases {
            let source = try #require(WorkoutSource(rawValue: testCase.source), "\(testCase.name)")
            let verdict = ClimbPacePolicy.verdict(steps: testCase.steps, duration: testCase.durationSeconds)

            #expect(Self.verdictName(verdict) == testCase.verdict, "\(testCase.name): verdict")
            #expect(verdict.isSaveable == testCase.saveable, "\(testCase.name): saveable")
            #expect(
                ClimbPacePolicy.leaderboardStatus(
                    origin: source.climbOrigin,
                    steps: testCase.steps,
                    duration: testCase.durationSeconds
                ).rawValue == testCase.deviceLeaderboardStatus,
                "\(testCase.name): device status"
            )
        }
    }

    /// What the device adds into its own board totals is what the server will count, for every
    /// climb Ascend did not measure, long ones included.
    @Test
    @MainActor
    func theDevicesBoardTotalsAgreeWithTheServerOnEveryUnmeasuredCase() throws {
        let vector = try Self.vector()

        for testCase in vector.cases {
            let source = try #require(WorkoutSource(rawValue: testCase.source), "\(testCase.name)")
            guard source.climbOrigin != .live else { continue }
            let workout = Workout(
                name: testCase.name, date: Date(), duration: testCase.durationSeconds,
                steps: testCase.steps, floors: Workout.stepsToFloors(testCase.steps), source: source
            )
            workout.leaderboardStatus = ClimbPacePolicy.leaderboardStatus(
                origin: source.climbOrigin, steps: testCase.steps, duration: testCase.durationSeconds
            )

            #expect(
                LeaderboardWorkoutSnapshot(workout: workout).countsTowardLeaderboards
                    == testCase.serverCountsOnLeaderboards,
                "\(testCase.name)"
            )
        }
    }

    // MARK: - Boundaries, written out

    /// 220 is the only pace limit, at any length: a half hour at 170 a minute counts on the
    /// device's board totals and a half hour at 230 does not.
    @Test
    @MainActor
    func aLongClimbCountsOnTheBoardsUpToTheCeilingAndNotPastIt() {
        func counts(steps: Int) -> Bool {
            let workout = Workout(
                name: "Typed", date: Date(), duration: 1_800,
                steps: steps, floors: Workout.stepsToFloors(steps), source: .manual
            )
            workout.leaderboardStatus = ClimbPacePolicy.leaderboardStatus(
                origin: .manual, steps: steps, duration: 1_800
            )
            return LeaderboardWorkoutSnapshot(workout: workout).countsTowardLeaderboards
        }

        #expect(counts(steps: 5_100), "170 a minute for 30 minutes")
        #expect(counts(steps: 6_600), "220 a minute for 30 minutes")
        #expect(!counts(steps: 6_900), "230 a minute for 30 minutes")
    }

    @Test
    func aClimbAtExactlyTheCeilingRanks() {
        // 6,600 steps in 30 minutes is 220 a minute, the same line a live climb is held to.
        #expect(ClimbPacePolicy.verdict(steps: 6_600, duration: 1_800) == .withinCeiling)
        #expect(ClimbPacePolicy.leaderboardCeilingStepsPerMinute == WorkoutPlausibilityPolicy.maximumAverageStepsPerMinute)
    }

    @Test
    func aClimbOneStepOverTheCeilingIsSavedAndKeptOffTheBoards() {
        let verdict = ClimbPacePolicy.verdict(steps: 6_601, duration: 1_800)

        guard case .aboveCeiling(let pace) = verdict else {
            Issue.record("expected aboveCeiling, got \(verdict)")
            return
        }
        #expect(pace > 220 && pace < 221)
        #expect(verdict.isSaveable)
        #expect(verdict.leaderboardStatus == .excluded)
    }

    @Test
    func aClimbAtTheAbsurdLineIsRefused() {
        // 9,000 steps in 30 minutes is exactly 300 a minute.
        let verdict = ClimbPacePolicy.verdict(steps: 9_000, duration: 1_800)

        guard case .absurd = verdict else {
            Issue.record("expected absurd, got \(verdict)")
            return
        }
        #expect(!verdict.isSaveable)
    }

    @Test
    func justUnderTheAbsurdLineStillSaves() {
        #expect(ClimbPacePolicy.verdict(steps: 8_999, duration: 1_800).isSaveable)
    }

    @Test
    func theMocksImpossibleClimbIsRefusedWithItsPace() {
        // 49,120 steps in 40:00, the screen the product owner drew: 1,228 a minute.
        guard case .absurd(let pace) = ClimbPacePolicy.verdict(steps: 49_120, duration: 2_400) else {
            Issue.record("expected absurd")
            return
        }
        #expect(Int(pace.rounded()) == 1_228)
    }

    @Test
    func aClimbWithNoStepsOrNoTimeHasNoPaceToJudge() {
        #expect(ClimbPacePolicy.stepsPerMinute(steps: 0, duration: 1_800) == nil)
        #expect(ClimbPacePolicy.stepsPerMinute(steps: 3_000, duration: 0) == nil)
        #expect(ClimbPacePolicy.verdict(steps: 0, duration: 1_800) == .withinCeiling)
        #expect(ClimbPacePolicy.verdict(steps: 3_000, duration: 0) == .withinCeiling)
    }

    @Test
    func anEntryWaitingForItsStepsIsNeverOnTheBoards() {
        #expect(ClimbPacePolicy.leaderboardStatus(origin: .manual, steps: 0, duration: 1_800) == .excluded)
        #expect(ClimbPacePolicy.leaderboardStatus(origin: .healthImport, steps: 0, duration: 1_800) == .excluded)
        // A live climb's zero is a finished measurement and keeps today's behaviour.
        #expect(ClimbPacePolicy.leaderboardStatus(origin: .live, steps: 0, duration: 1_800) == .eligible)
    }

    @Test
    func aLiveClimbIsNeverExcludedOnTheDeviceWhateverItsPace() {
        #expect(ClimbPacePolicy.leaderboardStatus(origin: .live, steps: 6_600, duration: 1_800) == .eligible)
        #expect(ClimbPacePolicy.leaderboardStatus(origin: .live, steps: 8_000, duration: 1_800) == .eligible)
    }

    @Test
    func theCeilingSitsAboveTheFastestMachineSettingAndTheMeasuredClimbers() {
        // StairMaster's top console setting, and the fastest of the 104 production climbs
        // measured on 2026-10-30. An honest climber at either must never be excluded.
        let fastestMachineSetting = Double(SPMMappingService.levelToSPM.last ?? 0)
        #expect(ClimbPacePolicy.leaderboardCeilingStepsPerMinute > fastestMachineSetting)
        #expect(ClimbPacePolicy.leaderboardCeilingStepsPerMinute > 127)
        // And the refusal line sits above the ceiling by a real band, so a saved-but-excluded
        // climb exists to be told about.
        #expect(ClimbPacePolicy.absurdStepsPerMinute > ClimbPacePolicy.leaderboardCeilingStepsPerMinute)
    }

    // MARK: - Stored climbs

    @Test
    func aLiveClimbKeepsTheSensorGateAndATypedOneTheRefusalLine() {
        // 250 a minute: past the 220 sensor gate, under the 300 line.
        #expect(
            WorkoutPlausibilityPolicy.hasPlausibleTotals(origin: .live, steps: 7_500, duration: 1_800) == false
        )
        #expect(
            WorkoutPlausibilityPolicy.hasPlausibleTotals(origin: .manual, steps: 7_500, duration: 1_800)
        )
        #expect(
            WorkoutPlausibilityPolicy.hasPlausibleTotals(origin: .manual, steps: 9_000, duration: 1_800) == false
        )
        #expect(
            WorkoutPlausibilityPolicy.hasPlausibleTotals(origin: .manual, steps: 3_000, duration: 0) == false
        )
    }

    @Test
    func aClimbFromBeforeTheAccountIsNeverPromisedARankingWhateverItsPace() {
        let joined = Date(timeIntervalSince1970: 1_800_000_000)
        let overPace = Workout(
            name: "Stair Stepper",
            date: joined.addingTimeInterval(-86_400),
            duration: 1_800,
            steps: 7_500,
            floors: Workout.stepsToFloors(7_500),
            source: .manual
        )
        let withinPace = Workout(
            name: "Stair Stepper",
            date: joined.addingTimeInterval(-86_400),
            duration: 1_800,
            steps: 3_000,
            floors: Workout.stepsToFloors(3_000),
            source: .appleHealth
        )

        let noSteps = Workout(
            name: "Stair Stepper",
            date: joined.addingTimeInterval(-86_400),
            duration: 1_800,
            steps: 0,
            floors: 0,
            source: .appleHealth
        )

        #expect(LoggedClimbCopy.savedNote(for: overPace, accountCreatedAt: joined) == LoggedClimbCopy.savedBeforeJoiningHistoryOnlyNote)
        #expect(LoggedClimbCopy.savedNote(for: noSteps, accountCreatedAt: joined) == LoggedClimbCopy.savedBeforeJoiningHistoryOnlyNote)
        #expect(LoggedClimbCopy.savedNote(for: withinPace, accountCreatedAt: joined) == LoggedClimbCopy.savedBeforeJoiningNote)
    }

    @Test
    func aClimbFromAfterTheAccountSaysOnlyWhatItsPaceEarned() {
        let joined = Date(timeIntervalSince1970: 1_800_000_000)
        let overPace = Workout(
            name: "Stair Stepper",
            date: joined.addingTimeInterval(86_400),
            duration: 1_800,
            steps: 7_500,
            floors: Workout.stepsToFloors(7_500),
            source: .manual
        )
        let withinPace = Workout(
            name: "Stair Stepper",
            date: joined.addingTimeInterval(86_400),
            duration: 1_800,
            steps: 3_000,
            floors: Workout.stepsToFloors(3_000),
            source: .manual
        )
        let live = Workout(
            name: "Stair Stepper",
            date: joined.addingTimeInterval(-86_400),
            duration: 1_800,
            steps: 7_500,
            floors: Workout.stepsToFloors(7_500),
            source: .headphoneMotion
        )

        #expect(
            LoggedClimbCopy.savedNote(for: overPace, accountCreatedAt: joined)
                == LoggedClimbCopy.savedOffTheBoardsNote(stepsPerMinute: 250)
        )
        #expect(LoggedClimbCopy.savedNote(for: withinPace, accountCreatedAt: joined) == nil)
        #expect(LoggedClimbCopy.savedNote(for: live, accountCreatedAt: joined) == nil, "a live climb needs no explaining")
    }

    @Test
    func aStoredClimbFlipsOnAndOffTheBoardsWhenItsStepsAreEdited() {
        let workout = Workout(
            name: "Stair Stepper",
            duration: 1_800,
            steps: 6_601,
            floors: Workout.stepsToFloors(6_601),
            source: .manual
        )
        #expect(workout.refreshLeaderboardStatus())
        #expect(workout.leaderboardStatus == .excluded)
        #expect(workout.exceedsPaceCeiling)

        workout.steps = 6_600
        workout.floors = Workout.stepsToFloors(6_600)
        #expect(workout.refreshLeaderboardStatus())
        #expect(workout.leaderboardStatus == .eligible)
        #expect(!workout.exceedsPaceCeiling)

        workout.duration = 1_700
        #expect(workout.refreshLeaderboardStatus())
        #expect(workout.leaderboardStatus == .excluded)

        // Nothing moved, so nothing flips: the check is not a thing that happens on a schedule.
        #expect(!workout.refreshLeaderboardStatus())
    }
}
