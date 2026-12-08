import Foundation
import SwiftData

/// The device's own aggregate for each open board window.
///
/// This is a **display-only optimistic cache**, not a standing. The standing lives in
/// `leaderboard_stats`, is derived server-side from the backed-up workouts
/// (`functions/src/leaderboardStats.ts`), and no client can write it. What this buys is
/// that a climber sees the session they just finished immediately, before the derivation
/// has run - `LeaderboardCurrentUserReconciler` overlays it onto the fetched board.
@Model
final class LeaderboardStats {
    /// 5: floors are decimal - a climb's exact floors, never rounded to a whole floor - so rows
    /// cached under 4 are rebuilt with exact totals. 4: totals count a long unmeasured climb again
    /// (the sustained limit was removed). 3 counted a session recorded twice once.
    static let currentSchemaVersion = 5

    var id: UUID
    var userId: String
    var timeFrame: String
    var periodIdentifier: String
    var periodStartAt: Date
    var schemaVersion: Int

    var totalSteps: Int
    /// The floors total rounded to a whole floor: the column every build before `AscendSchemaV8`
    /// wrote under the name `totalFloors`. Read `totalFloors`, never this.
    @Attribute(originalName: "totalFloors") var wholeTotalFloors: Int
    /// The exact floors total. Nil on a row cached before decimal floors, which
    /// `currentSchemaVersion` rebuilds the next time its board is read.
    var exactTotalFloors: Double?
    var totalWorkouts: Int
    var totalDuration: TimeInterval
    var averageStepsPerMinute: Double
    var averageFloorsPerMinute: Double

    var lastUpdated: Date

    init(
        userId: String,
        timeFrame: LeaderboardTimeFrame,
        period: LeaderboardPeriod,
        totalSteps: Int = 0,
        totalFloors: Double = 0,
        totalWorkouts: Int = 0,
        totalDuration: TimeInterval = 0,
        stepsPerMinute: Double = 0
    ) {
        self.id = UUID()
        self.userId = userId
        self.timeFrame = timeFrame.rawValue
        self.periodIdentifier = period.key
        self.periodStartAt = period.startAt
        self.schemaVersion = Self.currentSchemaVersion
        self.totalSteps = totalSteps
        self.wholeTotalFloors = Workout.wholeFloors(for: totalFloors)
        self.exactTotalFloors = totalFloors
        self.totalWorkouts = totalWorkouts
        self.totalDuration = totalDuration
        self.averageStepsPerMinute = stepsPerMinute
        self.averageFloorsPerMinute = 0
        self.lastUpdated = Date()
    }

    var totalFloors: Double {
        get { exactTotalFloors ?? Double(wholeTotalFloors) }
        set {
            exactTotalFloors = newValue
            wholeTotalFloors = Workout.wholeFloors(for: newValue)
        }
    }

    var timeFrameEnum: LeaderboardTimeFrame {
        LeaderboardTimeFrame(rawValue: timeFrame) ?? .allTime
    }

    var periodKey: String {
        get { periodIdentifier }
        set { periodIdentifier = newValue }
    }

    var stepsPerMinute: Double {
        get { averageStepsPerMinute }
        set { averageStepsPerMinute = newValue }
    }

    var hasActivity: Bool {
        totalWorkouts > 0 || totalSteps > 0 || totalFloors > 0 || totalDuration > 0
    }

    func replaceTotals(with aggregate: LeaderboardAggregate, period: LeaderboardPeriod, updatedAt: Date = Date()) {
        periodKey = period.key
        periodStartAt = period.startAt
        schemaVersion = Self.currentSchemaVersion
        totalSteps = aggregate.totalSteps
        totalFloors = aggregate.totalFloors
        totalWorkouts = aggregate.totalWorkouts
        totalDuration = aggregate.totalDuration
        stepsPerMinute = aggregate.stepsPerMinute
        averageFloorsPerMinute = aggregate.floorsPerMinute
        lastUpdated = updatedAt
    }

    func reset(for period: LeaderboardPeriod, updatedAt: Date = Date()) {
        replaceTotals(with: .zero, period: period, updatedAt: updatedAt)
    }

    func apply(delta: LeaderboardAggregate, period: LeaderboardPeriod, updatedAt: Date = Date()) {
        periodKey = period.key
        periodStartAt = period.startAt
        schemaVersion = Self.currentSchemaVersion
        totalSteps = max(0, totalSteps + delta.totalSteps)
        totalFloors = max(0, totalFloors + delta.totalFloors)
        totalWorkouts = max(0, totalWorkouts + delta.totalWorkouts)
        totalDuration = max(0, totalDuration + delta.totalDuration)

        let recalculated = LeaderboardAggregate(
            totalSteps: totalSteps,
            totalFloors: totalFloors,
            totalWorkouts: totalWorkouts,
            totalDuration: totalDuration
        )
        stepsPerMinute = recalculated.stepsPerMinute
        averageFloorsPerMinute = recalculated.floorsPerMinute
        lastUpdated = updatedAt
    }

    func value(for metric: LeaderboardMetric) -> Double {
        switch metric {
        case .climb:
            return Double(totalSteps)
        case .workouts:
            return Double(totalWorkouts)
        case .duration:
            return totalDuration
        case .pace:
            return stepsPerMinute
        }
    }
}
