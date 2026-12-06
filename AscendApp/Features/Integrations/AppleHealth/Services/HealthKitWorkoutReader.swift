import Foundation
import HealthKit

/// The one handle on Apple Health's workout records.
///
/// A protocol so the import rules run against a fake in tests and on a machine with no Health
/// database. The real reader is read-only: Ascend never writes a workout to Health.
@MainActor
protocol HealthWorkoutReading: AnyObject, Sendable {
    var isHealthDataAvailable: Bool { get }

    /// The stair workouts added since `anchorData`, starting on or after `earliest`.
    ///
    /// A nil anchor reads everything from `earliest`, which is how the first pass after
    /// connecting finds what is already there.
    func changes(since anchorData: Data?, startingOnOrAfter earliest: Date) async throws -> HealthWorkoutChanges

    /// A fresh read of these workouts, in one query. A workout Health no longer has is simply
    /// absent from the answer.
    func snapshots(for uuids: [UUID]) async throws -> [HealthWorkoutSnapshot]

    /// The steps Health counted inside these segments of time, or nil when it holds none.
    ///
    /// Only the share of a sample inside a segment counts. Sources that overlap - a watch and the
    /// phone in a pocket - are merged by Health and never added together, and a sample one app
    /// wrote twice is counted once.
    ///
    /// The second half of the step rule (`HealthWorkoutStepRule`): a stair workout that carries no
    /// steps of its own takes the steps Health counted while it ran.
    func stepCount(over segments: [DateInterval]) async throws -> HealthWindowStepRead?

    /// Every step sample touching a window, counted whole. This is the read imports made up to
    /// 1.3.0, which over-counted; only the recalculation asks for it, to prove that a stored count
    /// came from it. Remove with `HealthStepRecalculator`, by 2027-06-01.
    func wholeSampleStepCount(from start: Date, to end: Date) async throws -> Int?

    /// Registers for new workouts, including while the app is not running.
    ///
    /// `onChange` runs on the main actor for every notification and receives the completion
    /// handler HealthKit is waiting on. The handler must be called exactly once per
    /// notification, whatever happened: HealthKit stops delivering until it is.
    func startObserving(onChange: @escaping @MainActor (_ completion: @escaping @Sendable () -> Void) -> Void)

    func stopObserving()
}

/// A one-shot HealthKit completion handler, safe to carry across the actor hop.
///
/// `HKObserverQueryCompletionHandler` is thread-safe by Apple's documentation but not `Sendable`;
/// the box states that once, and refuses a second call, because a handler invoked twice is
/// undefined.
private final class ObserverCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: HKObserverQueryCompletionHandler?

    init(_ handler: @escaping HKObserverQueryCompletionHandler) {
        self.handler = handler
    }

    func callAsFunction() {
        lock.lock()
        let pending = handler
        handler = nil
        lock.unlock()
        pending?()
    }
}

@MainActor
final class HealthKitWorkoutReader: HealthWorkoutReading {
    static let shared = HealthKitWorkoutReader()

    private let healthStore: HKHealthStore
    private var observerQuery: HKObserverQuery?

    var isHealthDataAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    init(healthStore: HKHealthStore = HKHealthStore()) {
        self.healthStore = healthStore
    }

    /// The activity types a stair stepper session arrives under: stair stepper machines
    /// (`stairClimbing`) and stair workouts (`stairs`). Every other activity type is somebody
    /// else's workout and is never read.
    nonisolated static var stairActivityTypes: [HKWorkoutActivityType] {
        [.stairClimbing, .stairs]
    }

    nonisolated static func stairWorkoutPredicate() -> NSPredicate {
        NSCompoundPredicate(
            orPredicateWithSubpredicates: stairActivityTypes.map { HKQuery.predicateForWorkouts(with: $0) }
        )
    }

    func changes(since anchorData: Data?, startingOnOrAfter earliest: Date) async throws -> HealthWorkoutChanges {
        guard isHealthDataAvailable else {
            return HealthWorkoutChanges(added: [], anchorData: anchorData)
        }

        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            Self.stairWorkoutPredicate(),
            HKQuery.predicateForSamples(withStart: earliest, end: nil)
        ])
        let descriptor = HKAnchoredObjectQueryDescriptor<HKWorkout>(
            predicates: [.workout(predicate)],
            anchor: Self.unarchive(anchorData)
        )
        let result = try await descriptor.result(for: healthStore)
        return HealthWorkoutChanges(
            added: result.addedSamples.map(Self.snapshot(from:)),
            anchorData: Self.archive(result.newAnchor)
        )
    }

    func snapshots(for uuids: [UUID]) async throws -> [HealthWorkoutSnapshot] {
        guard isHealthDataAvailable, !uuids.isEmpty else { return [] }

        let descriptor = HKSampleQueryDescriptor<HKWorkout>(
            predicates: [.workout(HKQuery.predicateForObjects(with: Set(uuids)))],
            sortDescriptors: []
        )
        return try await descriptor.result(for: healthStore).map(Self.snapshot(from:))
    }

    func stepCount(over segments: [DateInterval]) async throws -> HealthWindowStepRead? {
        guard isHealthDataAvailable else { return nil }

        var total = 0.0
        var removedDuplicates = false
        for segment in segments {
            let merged = try await HealthKitWindowSum.sum(
                .stepCount, unit: .count(), in: segment, healthStore: healthStore
            )
            guard let merged, merged > 0 else { continue }
            let samples = try await HealthKitWindowSum.samples(
                .stepCount, unit: .count(), in: segment, healthStore: healthStore
            )
            if let unique = HealthQuantitySample.deduplicatedTotal(of: samples, within: segment) {
                total += min(unique, merged)
                removedDuplicates = true
            } else {
                total += merged
            }
        }
        return Self.wholeNumber(total).map {
            HealthWindowStepRead(steps: $0, removedDuplicates: removedDuplicates)
        }
    }

    func wholeSampleStepCount(from start: Date, to end: Date) async throws -> Int? {
        guard isHealthDataAvailable, end > start else { return nil }

        let descriptor = HKStatisticsQueryDescriptor(
            predicate: .quantitySample(
                type: HKQuantityType(.stepCount),
                predicate: HKQuery.predicateForSamples(withStart: start, end: end)
            ),
            options: .cumulativeSum
        )
        do {
            let sum = try await descriptor.result(for: healthStore)?
                .sumQuantity()?.doubleValue(for: .count())
            return sum.flatMap(Self.wholeNumber)
        } catch let error as HKError where error.code == .errorNoData {
            return nil
        }
    }

    func startObserving(onChange: @escaping @MainActor (_ completion: @escaping @Sendable () -> Void) -> Void) {
        guard isHealthDataAvailable, observerQuery == nil else { return }

        let workoutType = HKObjectType.workoutType()
        let query = HKObserverQuery(
            sampleType: workoutType,
            predicate: Self.stairWorkoutPredicate()
        ) { _, completionHandler, error in
            let completion = ObserverCompletion(completionHandler)
            // An error means HealthKit has nothing to say. It still waits for the handler.
            guard error == nil else {
                completion()
                return
            }
            Task { @MainActor in
                onChange { completion() }
            }
        }
        healthStore.execute(query)
        observerQuery = query

        healthStore.enableBackgroundDelivery(for: workoutType, frequency: .immediate) { _, _ in }
    }

    func stopObserving() {
        if let observerQuery {
            healthStore.stop(observerQuery)
        }
        observerQuery = nil
        healthStore.disableBackgroundDelivery(for: HKObjectType.workoutType()) { _, _ in }
    }

    // MARK: - Mapping

    /// A workout's numbers come from its own statistics, which are de-duplicated across the
    /// sources that wrote to it. A statistic Health did not collect reads as nil, never as zero.
    /// Steps that are nil here are looked for once more, over the time the workout ran
    /// (`HealthWorkoutStepRule`), before the workout is filed anywhere.
    nonisolated static func snapshot(from workout: HKWorkout) -> HealthWorkoutSnapshot {
        let countUnit = HKUnit.count()
        let beatsPerMinute = countUnit.unitDivided(by: .minute())

        let steps = workout.statistics(for: HKQuantityType(.stepCount))?
            .sumQuantity()?.doubleValue(for: countUnit)
        let averageHeartRate = workout.statistics(for: HKQuantityType(.heartRate))?
            .averageQuantity()?.doubleValue(for: beatsPerMinute)
        let maxHeartRate = workout.statistics(for: HKQuantityType(.heartRate))?
            .maximumQuantity()?.doubleValue(for: beatsPerMinute)
        let energy = workout.statistics(for: HKQuantityType(.activeEnergyBurned))?
            .sumQuantity()?.doubleValue(for: .kilocalorie())

        return HealthWorkoutSnapshot(
            uuid: workout.uuid,
            startDate: workout.startDate,
            endDate: workout.endDate,
            duration: workout.duration,
            steps: steps.flatMap(Self.wholeNumber),
            activeSegments: HealthWorkoutActiveTime.segments(
                start: workout.startDate,
                end: workout.endDate,
                duration: workout.duration,
                events: (workout.workoutEvents ?? []).compactMap(Self.activeTimeEvent)
            ),
            averageHeartRate: averageHeartRate.flatMap(Self.wholeNumber),
            maxHeartRate: maxHeartRate.flatMap(Self.wholeNumber),
            activeEnergyKilocalories: energy.flatMap(Self.wholeNumber),
            sourceName: workout.sourceRevision.source.name,
            activityTypeRawValue: workout.workoutActivityType.rawValue,
            sourceBundleIdentifier: workout.sourceRevision.source.bundleIdentifier
        )
    }

    private nonisolated static func activeTimeEvent(_ event: HKWorkoutEvent) -> HealthWorkoutActiveTime.Event? {
        let kind: HealthWorkoutActiveTime.Event.Kind? = switch event.type {
        case .pause: .pause
        case .resume: .resume
        case .motionPaused: .motionPaused
        case .motionResumed: .motionResumed
        default: nil
        }
        return kind.map { HealthWorkoutActiveTime.Event(kind: $0, date: event.dateInterval.start) }
    }

    private nonisolated static func wholeNumber(_ value: Double) -> Int? {
        guard value.isFinite, value > 0, value < Double(Int32.max) else { return nil }
        return Int(value.rounded())
    }

    // MARK: - Anchors

    nonisolated static func archive(_ anchor: HKQueryAnchor) -> Data? {
        try? NSKeyedArchiver.archivedData(withRootObject: anchor, requiringSecureCoding: true)
    }

    nonisolated static func unarchive(_ data: Data?) -> HKQueryAnchor? {
        guard let data else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: data)
    }
}
