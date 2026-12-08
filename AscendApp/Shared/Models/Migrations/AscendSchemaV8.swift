//
//  AscendSchemaV8.swift
//  AscendApp
//

import Foundation
import SwiftData

/// The store shape Ascend writes today: floors are decimal. A climber can stop partway up a floor,
/// so `Workout` keeps an exact `exactFloors` and `LeaderboardStats` an exact `exactTotalFloors`.
///
/// The stage is lightweight because nothing is converted in place. The whole-number columns keep
/// every value they held - renamed in code to `wholeFloors` and `wholeTotalFloors`, carried across
/// with `@Attribute(originalName:)` - and the decimal partners are optional, so a row written
/// before this version reads its whole count until something writes it again. That is the skill's
/// decomposition of a type change: a column cannot be reinterpreted from `Int` to `Double` in place,
/// because lightweight migration would drop it and every climb would lose its floors.
///
/// It also drops `LeaderboardStats.lastSyncedToFirestore` and `needsSync`, the vestigial publish
/// bookkeeping #307 left behind and scheduled for removal with the next migration of that model.
/// Nothing read either one. `LeaderboardStats` is a rebuildable display cache, and its
/// `currentSchemaVersion` moved to 5 with this version so every cached row is rebuilt with exact
/// floors the next time its board is read.
///
/// Unlike V1 through V7 this is not frozen - it is the live model set, and it moves with the
/// models. The next persisted-shape change becomes `AscendSchemaV9` and a new stage.
enum AscendSchemaV8: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(8, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            Workout.self,
            WorkoutSourceLink.self,
            WorkoutParticipation.self,
            WorkoutSyncOutboxEntry.self,
            ActiveHeadphoneWorkoutDraft.self,
            LeaderboardStats.self,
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
