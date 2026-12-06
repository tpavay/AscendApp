import Foundation
import SwiftData
import os

/// The one-time pass that re-reads Apple Health for climbs imported before the clipped step read.
///
/// Conservative by construction (`HealthStepRecalculationPolicy`): only imported Apple Health
/// climbs, only downward, only by a material amount, and never when anything is in doubt. The
/// count it replaces stays on the climb (`HealthImportProvenance.recalculation`), so any change
/// can be read back and reversed. A climb is asked about once; each launch asks about at most
/// `maximumClimbsPerLaunch`, newest first.
///
/// A corrected climb goes through the ordinary edit path - its pace is judged again, records and
/// Best Efforts rebuild, and the backup is republished, from which the server re-derives the
/// boards. Nothing here writes a standing.
///
/// One shot by nature. Remove by 2027-06-01, with `HealthWorkoutReading.wholeSampleStepCount`,
/// `HealthStepRecalculationPolicy` and `HealthStepRecalculationProgress`.
@MainActor
struct HealthStepRecalculator {
    /// Debug and Staging builds launched with this write nothing and log every decision.
    static let dryRunLaunchArgument = "-ascendHealthStepRecalculationDryRun"

    static var isDryRunRequested: Bool {
        #if DEBUG || STAGING
        ProcessInfo.processInfo.arguments.contains(dryRunLaunchArgument)
        #else
        false
        #endif
    }

    /// What one climb was asked and answered.
    struct Outcome: Equatable, Sendable {
        let climbID: UUID
        let storedSteps: Int
        /// Nil when the read itself failed, which says nothing about the climb.
        let decision: HealthStepRecalculationPolicy.Decision?
    }

    typealias Apply = @MainActor (ModelContext, [WorkoutMutation.Update], [Workout]) throws -> Void

    let reader: any HealthWorkoutReading
    let settings: AppleHealthImportSettings
    let featureFlags: RemoteFeatureFlagStore
    let joinDate: @MainActor () -> Date?
    let now: @MainActor () -> Date
    let apply: Apply
    var isDryRun = false

    private static let log = Logger(subsystem: "Ascend", category: "HealthStepRecalculation")
    private static let concurrentReads = 6

    private struct Candidate: Sendable {
        let climbID: UUID
        let healthUUID: UUID
    }

    private struct Asked: Sendable {
        let candidate: Candidate
        /// Nil when a read failed.
        let reading: HealthStepRecalculationPolicy.Reading?
        let read: HealthStepRead
    }

    /// Asks about the climbs that are due. `isStillCurrent` is read after the Health reads: a
    /// session that ended during them gets nothing written.
    @discardableResult
    func run(
        modelContext: ModelContext,
        userID: String,
        isStillCurrent: @MainActor () -> Bool
    ) async -> [Outcome] {
        var progress = settings.stepRecalculationProgress(for: userID)
        guard !progress.isComplete else { return [] }

        let open: [Candidate]
        do {
            open = try candidates(in: modelContext).filter { !progress.finished.contains($0.climbID) }
        } catch {
            record(failure: error, "apple_health_step_recalculation_query_failed")
            return []
        }
        guard !open.isEmpty else {
            if !isDryRun {
                progress.isComplete = true
                progress.deferred = [:]
                settings.setStepRecalculationProgress(progress, for: userID)
            }
            return []
        }
        let askedAt = now()
        let due = Array(
            open.lazy
                .filter { progress.deferred[$0.climbID].map { $0.nextAttemptAt <= askedAt } ?? true }
                .prefix(HealthStepRecalculationPolicy.maximumClimbsPerLaunch)
        )
        guard !due.isEmpty else { return [] }

        let answers = await ask(about: due)
        guard !Task.isCancelled, isStillCurrent() else { return [] }
        return settle(answers, progress: progress, modelContext: modelContext, userID: userID)
    }

    // MARK: - Which climbs

    /// Imported climbs with a count that no corrected read has produced, newest first. Only the
    /// columns needed to tell: a `Workout` carries its heart-rate series inline.
    private func candidates(in modelContext: ModelContext) throws -> [Candidate] {
        let imported = WorkoutSource.appleHealth.rawValue
        var descriptor = FetchDescriptor<Workout>(
            predicate: #Predicate { $0.sourceRawValue == imported && $0.steps > 0 && $0.healthKitUUID != nil },
            sortBy: [SortDescriptor(\.date, order: .reverse)]
        )
        descriptor.propertiesToFetch = [\.id, \.date, \.healthKitUUID, \.sourceMetadata]
        return try modelContext.fetch(descriptor).compactMap { climb in
            guard let uuid = climb.healthKitUUID.flatMap(UUID.init(uuidString:)),
                  Self.isUncorrected(climb.sourceMetadata) else { return nil }
            return Candidate(climbID: climb.id, healthUUID: uuid)
        }
    }

    /// Metadata this pass does not recognise is left alone, along with everything it describes.
    private static func isUncorrected(_ sourceMetadata: String?) -> Bool {
        guard let sourceMetadata, !sourceMetadata.isEmpty else { return true }
        guard let provenance = HealthImportProvenance.decode(from: sourceMetadata) else { return false }
        return provenance.stepRead == nil && provenance.recalculation == nil
    }

    // MARK: - Reading

    private func ask(about due: [Candidate]) async -> [Asked] {
        let found: [HealthWorkoutSnapshot]
        do {
            found = try await reader.snapshots(for: due.map(\.healthUUID))
        } catch {
            return due.map { Asked(candidate: $0, reading: nil, read: .window) }
        }
        let workouts = Dictionary(found.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })

        var answers: [Asked] = []
        let reader = self.reader
        await withTaskGroup(of: Asked.self) { group in
            var pending = due.makeIterator()
            func addNext() {
                guard let candidate = pending.next() else { return }
                let workout = workouts[candidate.healthUUID]
                group.addTask { await Self.read(candidate, workout: workout, using: reader) }
            }
            for _ in 0..<Self.concurrentReads { addNext() }
            for await answer in group {
                answers.append(answer)
                addNext()
            }
        }
        return answers
    }

    private nonisolated static func read(
        _ candidate: Candidate,
        workout: HealthWorkoutSnapshot?,
        using reader: any HealthWorkoutReading
    ) async -> Asked {
        guard let workout, (workout.steps ?? 0) <= 0 else {
            let reading = HealthStepRecalculationPolicy.Reading(
                workout: workout, wholeSampleSteps: nil, correctedSteps: nil
            )
            return Asked(candidate: candidate, reading: reading, read: .workout)
        }
        do {
            let whole = try await reader.wholeSampleStepCount(from: workout.startDate, to: workout.endDate)
            let corrected = try await reader.stepCount(over: workout.activeSegments)
            let reading = HealthStepRecalculationPolicy.Reading(
                workout: workout, wholeSampleSteps: whole, correctedSteps: corrected?.steps
            )
            return Asked(
                candidate: candidate,
                reading: reading,
                read: corrected?.removedDuplicates == true ? .windowDeduplicated : .window
            )
        } catch {
            return Asked(candidate: candidate, reading: nil, read: .window)
        }
    }

    // MARK: - Settling

    /// Everything from here is synchronous, so no other writer sees a half-applied correction.
    private func settle(
        _ answers: [Asked],
        progress: HealthStepRecalculationProgress,
        modelContext: ModelContext,
        userID: String
    ) -> [Outcome] {
        let ledger = HealthWorkoutLedger(modelContext: modelContext)
        let records = (try? ledger.records(forUUIDs: answers.map(\.candidate.healthUUID.uuidString))) ?? [:]
        let settledAt = now()
        let accountCreatedAt = joinDate()

        var progress = progress
        var outcomes: [Outcome] = []
        var updates: [WorkoutMutation.Update] = []
        var corrected: [Workout] = []
        var correctedIDs: [UUID] = []

        for answer in answers {
            let id = answer.candidate.climbID
            // Fetched again: the climb can have been edited or deleted during the reads.
            guard let climb = try? ledger.climb(withID: id), Self.isUncorrected(climb.sourceMetadata) else {
                progress.finish(id)
                continue
            }
            guard let reading = answer.reading else {
                progress.deferred[id] = .init(
                    since: progress.deferred[id]?.since,
                    nextAttemptAt: settledAt.addingTimeInterval(HealthStepRecalculationPolicy.readFailureRetryInterval)
                )
                outcomes.append(Outcome(climbID: id, storedSteps: climb.steps, decision: nil))
                continue
            }

            let record = records[answer.candidate.healthUUID.uuidString]
            let decision = HealthStepRecalculationPolicy.decision(
                climb: .init(
                    start: climb.date,
                    duration: climb.duration,
                    steps: climb.steps,
                    floors: climb.floors,
                    importedSteps: record?.importableSteps
                ),
                reading: reading
            )
            outcomes.append(Outcome(climbID: id, storedSteps: climb.steps, decision: decision))
            if isDryRun {
                Self.log.notice(
                    "dry run: climb \(id.uuidString, privacy: .public) stored \(climb.steps, privacy: .public) whole \(reading.wholeSampleSteps ?? -1, privacy: .public) corrected \(reading.correctedSteps ?? -1, privacy: .public) decision \(String(describing: decision), privacy: .public)"
                )
                continue
            }

            switch decision {
            case .keep:
                progress.finish(id)
            case .retry:
                let since = progress.deferred[id]?.since ?? settledAt
                if settledAt.timeIntervalSince(since) >= HealthStepRecalculationPolicy.retryHorizon {
                    progress.finish(id)
                } else {
                    progress.deferred[id] = .init(
                        since: since,
                        nextAttemptAt: settledAt.addingTimeInterval(HealthStepRecalculationPolicy.retryInterval)
                    )
                }
            case .correct(let steps):
                var provenance = HealthImportProvenance.decode(from: climb.sourceMetadata)
                    ?? reading.workout.map(HealthImportProvenance.init(snapshot:))
                    ?? HealthImportProvenance()
                provenance.stepRead = answer.read.rawValue
                provenance.recalculation = .init(
                    previousSteps: climb.steps,
                    previousFloors: climb.floors,
                    recalculatedAt: settledAt
                )
                // No audit, no change: a correction that could not be reversed is not made.
                guard let metadata = provenance.sourceMetadata else {
                    progress.finish(id)
                    continue
                }
                let before = LeaderboardWorkoutSnapshot(workout: climb)
                climb.steps = steps
                climb.recalculateFloorsFromSteps()
                climb.sourceMetadata = metadata
                climb.refreshLeaderboardStatus(featureFlags: featureFlags, accountCreatedAt: accountCreatedAt)
                // In the same save as the new count, so a correction cannot land without its upload.
                climb.markPendingRemoteUpsert(ownerUserId: userID, modifiedAt: settledAt)
                record?.steps = steps
                updates.append(.init(before: before, after: LeaderboardWorkoutSnapshot(workout: climb)))
                corrected.append(climb)
                correctedIDs.append(id)
            }
        }

        guard !isDryRun else { return outcomes }

        if !corrected.isEmpty {
            do {
                try modelContext.save()
                correctedIDs.forEach { progress.finish($0) }
            } catch {
                modelContext.rollback()
                record(failure: error, "apple_health_step_recalculation_save_failed")
                settings.setStepRecalculationProgress(progress, for: userID)
                return outcomes
            }
            do {
                try apply(modelContext, updates, corrected)
            } catch {
                record(failure: error, "apple_health_step_recalculation_derived_refresh_failed")
            }
        }
        settings.setStepRecalculationProgress(progress, for: userID)
        AppDiagnosticsRecorder.shared.record(
            "apple_health_step_recalculation",
            level: .info,
            details: ["asked": String(answers.count), "corrected": String(corrected.count)]
        )
        return outcomes
    }

    private func record(failure: any Error, _ name: String) {
        AppDiagnosticsRecorder.shared.record(
            name,
            level: .error,
            details: ["error": String(describing: type(of: failure))]
        )
    }
}

private extension HealthStepRecalculationProgress {
    mutating func finish(_ id: UUID) {
        finished.insert(id)
        deferred[id] = nil
    }
}
