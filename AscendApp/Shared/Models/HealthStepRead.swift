import Foundation

/// Which read produced an imported workout's steps (`HealthWorkoutStepRule`).
enum HealthStepRead: String, Equatable, Sendable {
    /// The workout's own step statistic.
    case workout
    /// The steps Health counted while the workout ran, clipped to that time.
    case window
    /// The same, with samples one app had written twice counted once.
    case windowDeduplicated = "window_deduplicated"
}
