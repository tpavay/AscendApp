import Foundation

/// Where the one-time step recalculation stands for one climber on one device.
///
/// Local on purpose: it records what this device has already asked its own Health data. A climb
/// that was corrected also says so on the climb itself (`HealthImportProvenance.recalculation`),
/// which travels with the backup, so no device corrects it twice.
///
/// Remove with `HealthStepRecalculator` by 2027-06-01.
struct HealthStepRecalculationProgress: Codable, Equatable, Sendable {
    struct Deferral: Codable, Equatable, Sendable {
        /// When Health first held nothing usable. Nil while only reads have failed.
        var since: Date?
        var nextAttemptAt: Date
    }

    /// Climbs that are settled: asked once and left alone for good.
    var finished: Set<UUID> = []
    var deferred: [UUID: Deferral] = [:]
    /// Nothing was left to ask about, so the store is not queried for this again.
    var isComplete = false
}
