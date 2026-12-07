import Foundation
import SwiftData
import Testing

@testable import AscendApp

/// Floors are decimal: a climber can stop partway up a floor, unlike a step. These follow one
/// climb typed as 12.5 floors from the keypad to every number that reads it - the saved workout,
/// the device's own board totals, the share figure and the document the cloud receives - and pin
/// that a whole count saved before any of this still reads exactly as it was stored.
@MainActor
struct DecimalFloorsTests {
    private static let english = Locale(identifier: "en_US")
    private static let german = Locale(identifier: "de_DE")
    private static let now = Date(timeIntervalSince1970: 1_790_000_000)

    // MARK: - The conversion and how a count reads

    @Test
    func stepsConvertToExactFloorsAndBack() {
        #expect(FloorsClimbed.count(forSteps: 200) == 12.5)
        #expect(FloorsClimbed.count(forSteps: 20) == 1.25)
        #expect(FloorsClimbed.count(forSteps: 3_200) == 200)
        #expect(Workout.stepsToFloors(8) == 0.5)

        #expect(FloorsClimbed.steps(forFloors: 12.5) == 200)
        // Steps are whole: 12.3 floors is 196.8 steps, which is 197.
        #expect(FloorsClimbed.steps(forFloors: 12.3) == 197)
        #expect(FloorsClimbed.steps(forFloors: 0) == 0)
        #expect(FloorsClimbed.steps(forFloors: -.infinity) == 0)
        #expect(FloorsClimbed.steps(forFloors: .nan) == 0)
    }

    @Test
    func aCountShowsADecimalOnlyWhenItIsNotWhole() {
        #expect(FloorsClimbed.formatted(77, locale: Self.english) == "77")
        #expect(FloorsClimbed.formatted(12.5, locale: Self.english) == "12.5")
        #expect(FloorsClimbed.formatted(1_204.5, locale: Self.english) == "1,204.5")
        // Rounded to tenths first, so a count a hair under a floor reads whole, never `77.0`.
        #expect(FloorsClimbed.formatted(76.97, locale: Self.english) == "77")
        #expect(FloorsClimbed.formatted(12.5, locale: Self.german) == "12,5")
    }

    @Test
    func onlyACountThatReadsOneTakesTheSingular() {
        #expect(FloorsClimbed.phrase(1, locale: Self.english) == "1 floor")
        #expect(FloorsClimbed.phrase(0.5, locale: Self.english) == "0.5 floors")
        #expect(FloorsClimbed.phrase(1.5, locale: Self.english) == "1.5 floors")
        #expect(FloorsClimbed.phrase(1.02, locale: Self.english) == "1 floor")
        #expect(FloorsClimbed.phrase(77, locale: Self.english) == "77 floors")
    }

    @Test
    func aWholeCountAnEarlierBuildStoredStillReadsAsDerivedFromItsSteps() {
        // 20 steps was stored as 1 floor; today it converts to 1.25. Both are the steps' own count.
        #expect(FloorsClimbed.isDerived(floors: 1, fromSteps: 20))
        #expect(FloorsClimbed.isDerived(floors: 1.25, fromSteps: 20))
        // A count the climber typed is not.
        #expect(!FloorsClimbed.isDerived(floors: 12.3, fromSteps: 197))
    }

    // MARK: - The keypad

    @Test
    func floorsTakeADecimalPointTypedOnTheKeypad() {
        var input = LoggedClimbInput(date: Self.now)
        input.select(unit: .floors)
        input.appendAmountDigit(1)
        input.appendAmountDigit(2)
        input.appendDecimalSeparator()
        #expect(input.amountDisplay(locale: Self.english) == "12.")
        input.appendAmountDigit(5)

        #expect(input.amountDigits == "12.5")
        #expect(input.amount == 12.5)
        #expect(input.floors == 12.5)
        #expect(input.steps == 200)
        #expect(input.amountDisplay(locale: Self.english) == "12.5")
        #expect(input.amountDisplay(locale: Self.german) == "12,5")
    }

    @Test
    func aFloorCountTakesOnePointAndOneDecimal() {
        var input = LoggedClimbInput(date: Self.now)
        input.select(unit: .floors)
        [1, 2].forEach { input.appendAmountDigit($0) }
        input.appendDecimalSeparator()
        input.appendDecimalSeparator()
        [5, 7].forEach { input.appendAmountDigit($0) }

        #expect(input.amountDigits == "12.5")
    }

    @Test
    func aPointOnAnEmptyFieldStartsHalfAFloor() {
        var input = LoggedClimbInput(date: Self.now)
        input.select(unit: .floors)
        input.appendDecimalSeparator()
        #expect(input.amountDigits == "0.")
        #expect(input.amount == nil, "a bare point is not a climb yet")

        input.appendAmountDigit(5)
        #expect(input.floors == 0.5)
        #expect(input.steps == 8)

        input.deleteLastAmountDigit()
        input.deleteLastAmountDigit()
        #expect(input.amountDigits.isEmpty, "deleting the point takes the zero it wrote with it")
    }

    @Test
    func stepsNeverTakeADecimalAndSwitchingToStepsKeepsTheWholePart() {
        var steps = LoggedClimbInput(date: Self.now)
        [3, 2].forEach { steps.appendAmountDigit($0) }
        steps.appendDecimalSeparator()
        #expect(steps.amountDigits == "32")

        var floors = LoggedClimbInput(date: Self.now)
        floors.select(unit: .floors)
        [1, 2].forEach { floors.appendAmountDigit($0) }
        floors.appendDecimalSeparator()
        floors.appendAmountDigit(5)
        floors.select(unit: .steps)

        #expect(floors.amountDigits == "12")
        #expect(floors.steps == 12)
    }

    @Test
    func theWholePartStillStopsAtSixDigitsWithRoomForTheDecimal() {
        var input = LoggedClimbInput(date: Self.now)
        input.select(unit: .floors)
        for _ in 0..<9 { input.appendAmountDigit(9) }
        input.appendDecimalSeparator()
        input.appendAmountDigit(5)

        #expect(input.amountDigits == "999999.5")
        #expect(input.amountDisplay(locale: Self.english) == "999,999.5")
    }

    @Test
    func theViewModelOffersTheDecimalKeyOnlyWhileFloorsAreBeingTyped() {
        let viewModel = LogClimbViewModel(now: Self.now)
        #expect(!viewModel.acceptsDecimal)

        viewModel.select(unit: .floors)
        #expect(viewModel.acceptsDecimal)
        viewModel.press(digit: 7)
        viewModel.pressDecimalSeparator()
        viewModel.press(digit: 5)
        #expect(viewModel.input.floors == 7.5)

        viewModel.focusedField = .time
        #expect(!viewModel.acceptsDecimal, "a console time is always whole")
        viewModel.pressDecimalSeparator()
        #expect(viewModel.input.timeEntry.isEmpty)
    }

    // MARK: - One climb of 12.5 floors, end to end

    @Test
    func aClimbLoggedAsTwelveAndAHalfFloorsReachesTheStatsAndTheBoards() throws {
        let context = try Self.makeModelContext()
        let userId = "climber-1"
        let referenceDate = Self.utcDate(year: 2026, month: 4, day: 10, hour: 12)

        var input = LoggedClimbInput(date: Self.utcDate(year: 2026, month: 4, day: 10, hour: 7))
        input.select(unit: .floors)
        [1, 2].forEach { input.appendAmountDigit($0) }
        input.appendDecimalSeparator()
        input.appendAmountDigit(5)
        [5, 0, 0].forEach { input.timeEntry.append($0) } // 5:00

        let typed = try #require(
            LoggedClimbService.makeWorkout(input: input, details: LoggedClimbDetails(), now: referenceDate)
        )
        #expect(typed.floors == 12.5)
        #expect(typed.steps == 200)
        #expect(typed.leaderboardStatus == .eligible)
        typed.ownerUserId = userId
        context.insert(typed)

        let live = Workout(
            name: "Empire State", date: Self.utcDate(year: 2026, month: 4, day: 10, hour: 9),
            duration: 1_800, steps: 3_000, floors: Workout.stepsToFloors(3_000), source: .headphoneMotion
        )
        live.ownerUserId = userId
        context.insert(live)
        try context.save()

        // The saved climb reads back exactly as typed.
        let stored = try context.fetch(FetchDescriptor<Workout>()).first { $0.id == typed.id }
        #expect(stored?.floors == 12.5)
        #expect(stored?.wholeFloors == 13)
        #expect(live.floors == 187.5)

        // The board aggregate the device overlays on the leaderboard.
        let aggregate = [typed, live].map(LeaderboardWorkoutSnapshot.init(workout:))
            .map(\.aggregate)
            .reduce(LeaderboardAggregate.zero, +)
        #expect(aggregate.totalFloors == 200)
        #expect(aggregate.totalSteps == 3_200)

        // The device's own totals for every open board window.
        let service = LeaderboardService()
        service.configure(modelContext: context)
        try service.rebuildCurrentStats(for: userId, workouts: [typed, live], referenceDate: referenceDate)
        let stats = try context.fetch(FetchDescriptor<LeaderboardStats>())
        #expect(!stats.isEmpty)
        for stat in stats {
            #expect(stat.totalFloors == 200, "\(stat.timeFrame)")
            #expect(stat.totalSteps == 3_200, "\(stat.timeFrame)")
        }

        // One climb of half a floor more moves every total by exactly that half.
        let delta = LeaderboardWorkoutSnapshot(
            id: UUID(), date: referenceDate.addingTimeInterval(-60), duration: 60,
            steps: 8, floors: 0.5, sessionKind: .typed
        )
        _ = try service.applyMutationImpact(
            LeaderboardMutationImpact.classify(.created([delta])), for: userId, referenceDate: referenceDate
        )
        let weekly = try context.fetch(FetchDescriptor<LeaderboardStats>()).first { $0.timeFrameEnum == .weekly }
        #expect(weekly?.totalFloors == 200.5)
        // 1,800 + 300 + 60 seconds is 36 minutes.
        #expect(weekly?.averageFloorsPerMinute == 200.5 / 36.0)
    }

    @Test
    func theShareCardStatesTheFloorsTheClimberTyped() {
        let workout = Workout(duration: 300, steps: 197, floors: 12.3, source: .manual)
        #expect(ShareSheetSubjectBuilder.floorsText(workout: workout, climb: nil) == FloorsClimbed.formatted(12.3))
    }

    // MARK: - The cloud document

    @Test
    func theCloudReceivesDecimalFloorsAndWholeOnesStayIntegers() throws {
        let typed = Workout(duration: 300, steps: 200, floors: 12.5, source: .manual)
        typed.markPendingRemoteUpsert(ownerUserId: "climber-1")
        let document = try WorkoutRemoteSyncMapper.snapshot(from: typed).document
        #expect(document.floors == 12.5)
        #expect(FirestoreFloors.value(document.floors) as? Double == 12.5)

        // A whole count is written exactly as every earlier build wrote it: an integer.
        let whole = FirestoreFloors.value(150)
        #expect(whole is Int)
        #expect(whole as? Int == 150)
    }

    @Test
    func aStoredFloorCountParsesWholeOrDecimalAndRefusesWhatNoClimbHolds() {
        #expect(FirestoreFloors.parse(150) == 150)
        #expect(FirestoreFloors.parse(Int64(150)) == 150)
        #expect(FirestoreFloors.parse(12.5) == 12.5)
        #expect(FirestoreFloors.parse(NSNumber(value: 12.5)) == 12.5)
        #expect(FirestoreFloors.parse(-1) == nil)
        #expect(FirestoreFloors.parse(Double.nan) == nil)
        #expect(FirestoreFloors.parse(Double.infinity) == nil)
        #expect(FirestoreFloors.parse("12.5") == nil)
        #expect(FirestoreFloors.parse(nil) == nil)
    }

    @Test
    func aWholeCountStoredBeforeDecimalFloorsReadsUnchanged() {
        let legacy = Workout(duration: 600, steps: 3_042, floors: 190, source: .headphoneMotion)
        legacy.exactFloors = nil
        #expect(legacy.floors == 190)

        legacy.floors = 190.125
        #expect(legacy.exactFloors == 190.125)
        #expect(legacy.wholeFloors == 190)
    }

    @Test
    func theParticipationSnapshotCarriesDecimalFloorsAndStillReadsWholeOnes() throws {
        let legacyJSON = Data(#"{"startedAt":0,"durationSeconds":300,"steps":192,"floors":12,"stepsPerMinute":38.4}"#.utf8)
        let legacy = try JSONDecoder().decode(WorkoutParticipationMetricsSnapshot.self, from: legacyJSON)
        #expect(legacy.floors == 12)

        let typed = WorkoutParticipationMetricsSnapshot(
            workout: Workout(duration: 300, steps: 200, floors: 12.5, source: .manual)
        )
        let roundTripped = try JSONDecoder().decode(
            WorkoutParticipationMetricsSnapshot.self,
            from: JSONEncoder().encode(typed)
        )
        #expect(roundTripped.floors == 12.5)
    }

    // MARK: - Helpers

    private static func makeModelContext() throws -> ModelContext {
        let container = try ModelContainer(
            for: Workout.self,
            WorkoutSourceLink.self,
            WorkoutParticipation.self,
            LeaderboardStats.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        return ModelContext(container)
    }

    private static func utcDate(year: Int, month: Int, day: Int, hour: Int = 0) -> Date {
        var components = DateComponents()
        components.calendar = WeekConfiguration.calendar(timeZone: LeaderboardTimeFrame.canonicalTimeZone)
        components.timeZone = LeaderboardTimeFrame.canonicalTimeZone
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        return components.date!
    }
}
