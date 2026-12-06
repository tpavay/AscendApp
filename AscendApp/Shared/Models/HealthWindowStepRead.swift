import Foundation

/// What Health counted over the time a workout ran.
struct HealthWindowStepRead: Equatable, Sendable {
    let steps: Int
    /// Whether samples one app had written twice were counted once.
    let removedDuplicates: Bool
}
