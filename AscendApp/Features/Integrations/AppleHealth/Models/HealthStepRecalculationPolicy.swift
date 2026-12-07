import Foundation

/// Whether one climb imported before the clipped step read gets a new number.
///
/// The pre-fix read counted every step sample touching a workout whole, so some stored counts
/// include walking from outside the workout, and pauses, and twice-written samples. This decides,
/// for one climb, whether the corrected read is solid enough to change it. It only ever lowers a
/// count, and anything it cannot prove stays exactly as stored. Pure, so every way of leaving a
/// climb alone is a test.
///
/// Remove with `HealthStepRecalculator` by 2027-06-01.
enum HealthStepRecalculationPolicy {
    /// A change has to be at least this many steps **and** ``minimumDropShare`` of the stored
    /// count.
    ///
    /// Clipping splits an edge sample by time, which is an estimate: a drop under a twentieth of
    /// the climb is about the size of that estimate, and one under fifty steps is under a minute of
    /// stair stepping. The reads this exists to repair moved counts by 22 to 70 per cent.
    static let minimumDrop = 50
    static let minimumDropShare = 0.05

    /// How many climbs one launch reads Health for.
    static let maximumClimbsPerLaunch = 50

    /// How far a stored start or duration may sit from the workout's and still be the same timing.
    static let timingTolerance: TimeInterval = 1

    /// Health can be locked, still syncing from a watch, or simply empty for a while.
    static let retryInterval: TimeInterval = 24 * 60 * 60
    static let readFailureRetryInterval: TimeInterval = 60 * 60
    /// After this long of Health holding nothing usable, the climb keeps its number for good.
    static let retryHorizon: TimeInterval = 14 * 24 * 60 * 60

    struct Climb: Equatable, Sendable {
        let start: Date
        let duration: TimeInterval
        let steps: Int
        let floors: Double
        /// What the ledger says this workout imported as.
        let importedSteps: Int?
    }

    struct Reading: Equatable, Sendable {
        /// The workout as Health holds it now, or nil when it holds it no longer.
        let workout: HealthWorkoutSnapshot?
        /// The pre-fix read: every sample touching the window, whole.
        let wholeSampleSteps: Int?
        /// The corrected read.
        let correctedSteps: Int?
    }

    enum Decision: Equatable, Sendable {
        case correct(steps: Int)
        case keep(KeepReason)
        /// Nothing can be told yet.
        case retry(RetryReason)
    }

    enum KeepReason: String, Equatable, Sendable {
        case noStoredSteps = "no_stored_steps"
        case timingChanged = "timing_changed"
        case workoutOwnSteps = "workout_own_steps"
        case edited
        case correctedUnusable = "corrected_unusable"
        case notLower = "not_lower"
        case immaterial
    }

    enum RetryReason: String, Equatable, Sendable {
        case workoutNotFound = "workout_not_found"
        case emptyRead = "empty_read"
        /// Health now holds less than the stored count was read from, so a lower corrected number
        /// would not prove the stored one was wrong.
        case healthDataChanged = "health_data_changed"
    }

    static func decision(climb: Climb, reading: Reading) -> Decision {
        guard climb.steps > 0 else { return .keep(.noStoredSteps) }
        guard let workout = reading.workout else { return .retry(.workoutNotFound) }
        guard abs(workout.startDate.timeIntervalSince(climb.start)) <= timingTolerance,
              abs(workout.duration - climb.duration) <= timingTolerance else {
            return .keep(.timingChanged)
        }
        // The workout's own step statistic was never read through the window.
        if let own = workout.steps, own > 0 { return .keep(.workoutOwnSteps) }
        // A climb logged in floors, or edited, no longer carries floors derived from its steps.
        guard FloorsClimbed.isDerived(floors: climb.floors, fromSteps: climb.steps) else {
            return .keep(.edited)
        }
        guard let whole = reading.wholeSampleSteps, whole > 0,
              let corrected = reading.correctedSteps, corrected > 0 else {
            return .retry(.emptyRead)
        }
        guard whole >= climb.steps else { return .retry(.healthDataChanged) }
        // The stored number has to be one an import produced. A climber's own correction is theirs.
        guard climb.importedSteps == climb.steps
                || AppleHealthImportPolicy.importableSteps(whole, duration: climb.duration) == climb.steps else {
            return .keep(.edited)
        }
        guard let usable = AppleHealthImportPolicy.importableSteps(corrected, duration: climb.duration) else {
            return .keep(.correctedUnusable)
        }
        guard usable < climb.steps else { return .keep(.notLower) }
        let drop = climb.steps - usable
        guard drop >= minimumDrop, Double(drop) >= Double(climb.steps) * minimumDropShare else {
            return .keep(.immaterial)
        }
        return .correct(steps: usable)
    }
}
