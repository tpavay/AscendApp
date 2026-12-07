//
//  AscendSchemaV7.swift
//  AscendApp
//

import Foundation
import SwiftData

/// The store shape Ascend writes today: V6's fourteen models plus `HealthWorkoutRecord`, the
/// ledger behind Apple Health import - one row per Health stair workout Ascend has met, keyed by
/// its HealthKit UUID, holding whether it is waiting, imported, skipped or covered by a live climb.
///
/// A new model and nothing else, so the stage is lightweight and no existing row is touched or
/// interpreted. No model V6 names changed shape, which is why V6 still names the live types and
/// needs no frozen copies, the way V4 added `WorkoutSyncOutboxEntry`. The ledger starts empty on
/// every device: workouts a climber already imported before the ledger existed cannot exist,
/// because the import that wrote them is this one.
///
/// Frozen by `AscendSchemaV8`, which made floors decimal. `Workout`, `WorkoutSourceLink`,
/// `WorkoutParticipation` and `LeaderboardStats` carry their own copies below, the shapes every
/// build from V6 to V7 wrote: V8 renamed `Workout.floors` and `LeaderboardStats.totalFloors` and gave
/// each a decimal partner, and a version that named the live type would describe columns it never
/// shipped, so a real V7 store would match no version in the plan and `ModelContainer.init` would
/// abort. The workout trio travels together because `Workout` owns cascade relationships to the
/// other two. V6 names these same copies - none of them changed between V6 and V7 - and V1 through
/// V5 name the same `LeaderboardStats` copy, which never changed shape before V8. Every other model
/// is byte-identical between V7 and V8 and is listed by its live type.
enum AscendSchemaV7: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(7, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            AscendSchemaV7.Workout.self,
            AscendSchemaV7.WorkoutSourceLink.self,
            AscendSchemaV7.WorkoutParticipation.self,
            WorkoutSyncOutboxEntry.self,
            ActiveHeadphoneWorkoutDraft.self,
            AscendSchemaV7.LeaderboardStats.self,
            Routine.self,
            RoutineFolder.self,
            ClimbAttempt.self,
            PendingMediaUpload.self,
            PendingWorkoutDeletion.self,
            PendingRoutineDeletion.self,
            BestEffortCacheEntry.self,
            BestEffortCacheMetadata.self,
            HealthWorkoutRecord.self
        ]
    }
}

extension AscendSchemaV7 {
    /// `Workout` as V6 and V7 shipped it: V5's columns plus `leaderboardStatusRawValue`, with floors
    /// still a whole number in a column named `floors`.
    @Model
    final class Workout {
        var id: UUID = UUID()
        var name: String = ""
        var date: Date = Date()
        var duration: TimeInterval = 0
        var steps: Int = 0
        var floors: Int = 0
        var stepsPerFloor: Int = 16
        var notes: String = ""
        var createdAt: Date = Date()
        var ownerUserId: String?
        var lastModifiedAt: Date = Date()
        var lastRemoteSyncAt: Date?
        var lastRemoteHeartRateSeriesStoragePath: String?
        var lastRemoteHeartRateSeriesReferenceData: Data?
        var heartRateRestoreStatusRawValue: String = WorkoutHeartRateRestoreStatus.notNeeded.rawValue
        var heartRateRestoreErrorCode: String?
        var remoteSyncStatusRawValue: String = WorkoutRemoteSyncStatus.pendingUpsert.rawValue
        var lastRemoteSyncError: String?
        var avgHeartRate: Int?
        var maxHeartRate: Int?
        var caloriesBurned: Int?
        var effortRating: Double?
        var heartRateData: Data?
        var averageMETs: Double?
        var sourceRawValue: String = WorkoutSource.manual.rawValue
        var integrityLevel: DataIntegrityLevel = DataIntegrityLevel.unverified
        var leaderboardStatusRawValue: String = LeaderboardStatus.eligible.rawValue
        var deviceModel: String?
        var sourceMetadata: String?
        var healthKitUUID: String?
        var hevyWorkoutId: String?
        var photos: [Photo] = []
        var highlightedPhotoId: UUID?
        @Relationship(deleteRule: .cascade, inverse: \WorkoutSourceLink.workout)
        var sourceLinks: [WorkoutSourceLink] = []
        @Relationship(deleteRule: .cascade, inverse: \WorkoutParticipation.workout)
        var participations: [WorkoutParticipation] = []
        var weightConfigurationData: Data?
        var percentileScoresData: Data?
        var effortScoreValue: Double?
        var equivalentLevelValue: Int?

        init(
            id: UUID = UUID(),
            name: String = "Workout",
            date: Date = Date(),
            duration: TimeInterval = 0,
            steps: Int = 0,
            floors: Int = 0,
            source: WorkoutSource = .manual,
            leaderboardStatus: LeaderboardStatus = .eligible
        ) {
            self.id = id
            self.name = name
            self.date = date
            self.duration = duration
            self.steps = steps
            self.floors = floors
            self.createdAt = date
            self.lastModifiedAt = date
            self.sourceRawValue = source.rawValue
            self.integrityLevel = source.isVerified ? .verified : .unverified
            self.leaderboardStatusRawValue = leaderboardStatus.rawValue
        }
    }

    @Model
    final class WorkoutSourceLink {
        var id: UUID = UUID()
        private var providerRawValue: String = WorkoutProvider.appleHealth.rawValue
        var externalRecordID: String = ""
        var providerWindowStart: Date = Date()
        var providerWindowEnd: Date = Date()
        private var timingPrecisionRawValue: String = TimingPrecision.exact.rawValue
        var linkedAt: Date = Date()
        var importedAt: Date = Date()
        var sourceName: String?
        var sourceBundleIdentifier: String?
        var deviceModel: String?
        var metadataJSON: String?
        var workout: Workout?

        init(
            provider: WorkoutProvider,
            externalRecordID: String,
            providerWindowStart: Date,
            providerWindowEnd: Date,
            workout: Workout?
        ) {
            self.id = UUID()
            self.providerRawValue = provider.rawValue
            self.externalRecordID = externalRecordID
            self.providerWindowStart = providerWindowStart
            self.providerWindowEnd = providerWindowEnd
            self.workout = workout
        }
    }

    @Model
    final class WorkoutParticipation {
        var id: UUID = UUID()
        var workoutId: UUID = UUID()
        var userId: String?
        var contextTypeRawValue: String = WorkoutParticipationContextType.routine.rawValue
        var contextId: String = ""
        var contextVersion: Int = 1
        var rulesVersion: Int = 1
        var roleRawValue: String = WorkoutParticipationRole.primary.rawValue
        var leaderboardEligible: Bool = false
        var verificationTierRawValue: String = WorkoutParticipationVerificationTier.unverified.rawValue
        var metricsSnapshotData: Data?
        var createdAt: Date = Date()
        var workout: Workout?

        init(workout: Workout?, contextId: String) {
            self.id = UUID()
            self.workoutId = workout?.id ?? UUID()
            self.contextId = contextId
            self.workout = workout
        }
    }

    /// `LeaderboardStats` as every version from V1 through V7 shipped it: a whole-number
    /// `totalFloors`, and the two vestigial publish-bookkeeping columns V8 dropped.
    @Model
    final class LeaderboardStats {
        var id: UUID = UUID()
        var userId: String = ""
        var timeFrame: String = ""
        var periodIdentifier: String = ""
        var periodStartAt: Date = Date()
        var schemaVersion: Int = 1
        var totalSteps: Int = 0
        var totalFloors: Int = 0
        var totalWorkouts: Int = 0
        var totalDuration: TimeInterval = 0
        var averageStepsPerMinute: Double = 0
        var averageFloorsPerMinute: Double = 0
        var lastUpdated: Date = Date()
        var lastSyncedToFirestore: Date?
        var needsSync: Bool = true

        init(
            userId: String,
            timeFrame: String,
            periodIdentifier: String,
            periodStartAt: Date,
            schemaVersion: Int,
            totalSteps: Int,
            totalFloors: Int
        ) {
            self.id = UUID()
            self.userId = userId
            self.timeFrame = timeFrame
            self.periodIdentifier = periodIdentifier
            self.periodStartAt = periodStartAt
            self.schemaVersion = schemaVersion
            self.totalSteps = totalSteps
            self.totalFloors = totalFloors
        }
    }
}
