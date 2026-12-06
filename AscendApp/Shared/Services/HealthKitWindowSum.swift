import Foundation
import HealthKit

/// A cumulative Health quantity inside a window, and only inside it.
///
/// A plain statistics query over a date predicate sums **the whole value** of every sample that so
/// much as touches the window, including the part outside it: a two-hour step sample around a
/// 45-minute workout counts in full. A statistics *collection* query splits each sample across its
/// intervals by time, so one interval the length of the window is the clipped sum. Health still
/// merges the sources that overlap, so a watch and a phone are never added together.
enum HealthKitWindowSum {
    /// The clipped sum, or nil when Health holds nothing there. Throws when the read fails.
    static func sum(
        _ identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        in window: DateInterval,
        healthStore: HKHealthStore
    ) async throws -> Double? {
        guard window.duration > 0 else { return nil }
        let descriptor = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(
                type: HKQuantityType(identifier),
                predicate: HKQuery.predicateForSamples(withStart: window.start, end: window.end)
            ),
            options: .cumulativeSum,
            anchorDate: window.start,
            // Whole seconds, rounded up, so the one interval covers the window.
            intervalComponents: DateComponents(second: Int(window.duration.rounded(.up)))
        )
        do {
            let collection = try await descriptor.result(for: healthStore)
            return collection.statistics(for: window.start)?.sumQuantity()?.doubleValue(for: unit)
        } catch let error as HKError where error.code == .errorNoData {
            // Health's way of saying the window holds no samples.
            return nil
        }
    }

    /// The raw samples touching a window, for finding the ones an app wrote twice.
    static func samples(
        _ identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        in window: DateInterval,
        healthStore: HKHealthStore
    ) async throws -> [HealthQuantitySample] {
        let descriptor = HKSampleQueryDescriptor<HKQuantitySample>(
            predicates: [.quantitySample(
                type: HKQuantityType(identifier),
                predicate: HKQuery.predicateForSamples(withStart: window.start, end: window.end)
            )],
            sortDescriptors: []
        )
        return try await descriptor.result(for: healthStore).map { sample in
            HealthQuantitySample(
                source: sample.sourceRevision.source.bundleIdentifier,
                start: sample.startDate,
                end: sample.endDate,
                value: sample.quantity.doubleValue(for: unit)
            )
        }
    }
}
