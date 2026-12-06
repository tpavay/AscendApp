import Foundation
@preconcurrency import FirebaseFirestore

/// What `ProfileScreenViewModel` reads from the cloud, so a test can stand in for the network.
protocol ProfileRemoteReading: Sendable {
    func fetchRemoteBundle(userId: String) async throws -> ProfileRemoteBundle
    func fetchAchievements(userId: String) async throws -> [ProfileAchievementRecord]
    func fetchStats(userId: String) async throws -> ProfileStatsSnapshot?
}

final class ProfileRepository: ProfileRemoteReading, Sendable {
    static let shared = ProfileRepository()

    private let db = Firestore.firestore()

    private init() {}

    func fetchRemoteBundle(userId: String) async throws -> ProfileRemoteBundle {
        async let identity = fetchPublicIdentity(userId: userId)
        async let stats = fetchStats(userId: userId)
        async let achievements = fetchAchievements(userId: userId)
        async let workouts = fetchWorkoutSummaries(userId: userId, limit: 60)

        return try await ProfileRemoteBundle(
            identity: identity,
            stats: stats,
            achievements: achievements,
            workoutSummaries: workouts
        )
    }

    func fetchPublicIdentity(userId: String) async throws -> ProfileUserIdentity? {
        let document = try await publicProfileDocument(userId: userId).getDocument()
        guard let data = document.data() else { return nil }
        return parseIdentity(userId: userId, data: data)
    }

    func fetchStats(userId: String) async throws -> ProfileStatsSnapshot? {
        let document = try await statsDocument(userId: userId).getDocument()
        guard let data = document.data() else { return nil }
        return parseStats(data)
    }

    func fetchAchievements(userId: String) async throws -> [ProfileAchievementRecord] {
        let snapshot = try await db.collection("users")
            .document(userId)
            .collection("achievements")
            .order(by: "earnedAt", descending: true)
            .limit(to: 200)
            .getDocuments()

        return snapshot.documents.compactMap { document in
            parseAchievement(id: document.documentID, data: document.data())
        }
    }

    func fetchWorkoutSummaries(userId: String, limit: Int) async throws -> [ProfileWorkoutSummary] {
        let snapshot = try await db.collection("users")
            .document(userId)
            .collection("profile_workouts")
            .order(by: "startedAt", descending: true)
            .limit(to: max(limit, 0))
            .getDocuments()

        return snapshot.documents.compactMap { document in
            parseWorkoutSummary(id: document.documentID, data: document.data())
        }
    }

    func upsertPublicIdentity(_ identity: ProfileUserIdentity) async throws {
        let document = publicProfileDocument(userId: identity.userId)
        _ = try await db.runTransaction { transaction, errorPointer -> Any? in
            do {
                let publication = try ProfileIdentityPersistenceAdapter
                    .validatedFields(for: identity)
                let snapshot = try transaction.getDocument(document)
                let data = Self.publicIdentityPayload(
                    identity,
                    publication: publication,
                    advancesIdentityVersion: Self.publicIdentityNeedsVersionAdvance(
                        publication: publication,
                        existingData: snapshot.data()
                    )
                )
                transaction.setData(data, forDocument: document, merge: true)
                return nil
            } catch let error as NSError {
                errorPointer?.pointee = error
                return nil
            }
        }
    }

    static func publicIdentityPayload(
        _ identity: ProfileUserIdentity,
        publication: PublicIdentityPublication,
        advancesIdentityVersion: Bool
    ) -> [String: Any] {
        var data: [String: Any] = [
            "userId": identity.userId,
            "displayName": publication.displayName,
            "photoURL": publication.photoURL?.absoluteString ?? "",
            "identityPolicyVersion": PublicClimberIdentity.policyVersion,
            "lastUpdated": FieldValue.serverTimestamp()
        ]
        if advancesIdentityVersion {
            data["identityChangedAt"] = FieldValue.serverTimestamp()
        }

        if let age = identity.age {
            data["age"] = age
        }
        if let gender = identity.gender {
            data["gender"] = gender.rawValue
        }
        if let weightKg = identity.weightKg {
            data["weight_kg"] = weightKg
        }
        if let heightCm = identity.heightCm {
            data["height_cm"] = heightCm
        }
        if let city = identity.locationCity {
            data["location_city"] = city
        }
        if let country = identity.locationCountryCode {
            data["location_country"] = country.uppercased()
        }
        if let region = identity.locationRegionCode {
            data["location_region"] = region
        }
        if let joinedAt = identity.joinedAt {
            data["joined_at"] = Timestamp(date: joinedAt)
        }

        return data
    }

    static func publicIdentityNeedsVersionAdvance(
        publication: PublicIdentityPublication,
        existingData: [String: Any]?
    ) -> Bool {
        guard let existingData else {
            return true
        }
        let policyVersion = (existingData["identityPolicyVersion"] as? Int) ??
            (existingData["identityPolicyVersion"] as? NSNumber)?.intValue
        let hasIdentityTimestamp = existingData["identityChangedAt"] is Timestamp

        return existingData["displayName"] as? String != publication.displayName ||
            existingData["photoURL"] as? String !=
                (publication.photoURL?.absoluteString ?? "") ||
            policyVersion != PublicClimberIdentity.policyVersion ||
            !hasIdentityTimestamp
    }

    /// Publishes the stats, honouring the climber's heart-rate visibility.
    ///
    /// The choice is read from the document inside the same transaction that writes it, so a
    /// device that has not heard about a switch flipped on another device still publishes no
    /// heart rate - and the rules reject the write outright if it tried. `heartRatePublic` is
    /// only passed by the switch itself, which is the one place the choice changes.
    func upsertStats(
        userId: String,
        stats: ProfileStatsSnapshot,
        heartRatePublic: Bool? = nil
    ) async throws {
        let document = statsDocument(userId: userId)
        _ = try await db.runTransaction { transaction, errorPointer -> Any? in
            do {
                let stored = try transaction.getDocument(document).data()?[Self.heartRatePublicField]
                let isPublic = heartRatePublic ?? ProfileHeartRateVisibility.isPublic(stored: stored)
                transaction.setData(
                    Self.statsPayload(stats, isHeartRatePublic: isPublic),
                    forDocument: document,
                    merge: true
                )
                return nil
            } catch let error as NSError {
                errorPointer?.pointee = error
                return nil
            }
        }
    }

    /// Records the "Show my heart rate on my profile" choice and applies it to the published
    /// aggregates in one transaction, touching nothing else on the document: hidden deletes both,
    /// shown writes `heartRate`'s values and deletes any it lacks. Returns `false`, having written
    /// nothing, when the climber has no published stats yet - the caller publishes them whole.
    func setHeartRateVisibility(
        userId: String,
        isPublic: Bool,
        heartRate: ProfileHeartRateSummary?
    ) async throws -> Bool {
        let document = statsDocument(userId: userId)
        let existed = try await db.runTransaction { transaction, errorPointer -> Any? in
            do {
                guard try transaction.getDocument(document).exists else { return false }
                transaction.updateData(
                    [
                        Self.heartRatePublicField: isPublic,
                        "average_heart_rate_bpm": Self.valueOrDelete(isPublic ? heartRate?.averageBpm : nil),
                        "max_heart_rate_bpm": Self.valueOrDelete(isPublic ? heartRate?.maxBpm : nil)
                    ],
                    forDocument: document
                )
                return true
            } catch let error as NSError {
                errorPointer?.pointee = error
                return nil
            }
        }
        return (existed as? Bool) ?? false
    }

    /// Whether the climber shows their heart rate on their profile. A climber who never chose
    /// shows it, which is the default the switch starts from.
    func fetchHeartRatePublic(userId: String) async throws -> Bool {
        let document = try await statsDocument(userId: userId).getDocument()
        return ProfileHeartRateVisibility.isPublic(stored: document.data()?[Self.heartRatePublicField])
    }

    static let heartRatePublicField = "heart_rate_public"

    static func statsPayload(_ stats: ProfileStatsSnapshot, isHeartRatePublic: Bool) -> [String: Any] {
        [
            "total_climbs_completed": stats.totalClimbsCompleted,
            "total_first_ascents": stats.totalFirstAscents,
            "lifetime_total_steps": stats.lifetimeTotalSteps,
            "lifetime_duration_seconds": stats.lifetimeDurationSeconds,
            "total_climbs": stats.totalClimbs,
            "average_steps_per_minute": stats.averageStepsPerMinute,
            "top_1_finishes": stats.achievementCounts.top1,
            "top_3_finishes": stats.achievementCounts.top3,
            "top_10_finishes": stats.achievementCounts.top10,
            "top_100_finishes": stats.achievementCounts.top100,
            "most_completed_climb_id": stats.mostCompletedClimbId ?? "",
            "current_streak_weeks": stats.currentStreakWeeks,
            "best_streak_weeks": stats.bestStreakWeeks,
            "pr_most_steps": stats.prMostSteps,
            "pr_longest_climb_seconds": stats.prLongestClimbSeconds,
            "pr_highest_spm": stats.prHighestSPM,
            "lastUpdated": FieldValue.serverTimestamp(),
            // Migration: drop the misnamed `_weeks` keys these counts used to live under.
            // Rules validate the merged document with `hasOnly`, so leaving them behind
            // would make every write fail. Remove after 2026-10-01, once published
            // profiles have all been rewritten.
            "top_1_weeks": FieldValue.delete(),
            "top_3_weeks": FieldValue.delete(),
            "top_10_weeks": FieldValue.delete(),
            "top_100_weeks": FieldValue.delete(),
            // Optional, and deleted rather than left behind when the climber no longer has any
            // heart rate or has hidden it: the comparison hides a row off an absent field, and a
            // stale number would otherwise outlive the climbs it came from.
            heartRatePublicField: isHeartRatePublic,
            "average_heart_rate_bpm": valueOrDelete(isHeartRatePublic ? stats.heartRate?.averageBpm : nil),
            "max_heart_rate_bpm": valueOrDelete(isHeartRatePublic ? stats.heartRate?.maxBpm : nil)
        ]
    }

    private static func valueOrDelete(_ value: Int?) -> Any {
        value.map { $0 as Any } ?? FieldValue.delete()
    }

    func replaceWorkoutSummaries(userId: String, summaries: [ProfileWorkoutSummary]) async throws {
        let collection = db.collection("users")
            .document(userId)
            .collection("profile_workouts")
        let existing = try await collection.getDocuments()
        // The mirror is keyed by workout document id, so it obeys the same one-spelling rule
        // the private workout collection does. A case-variant id here would publish a second
        // row for the same workout and the rules reject it outright.
        let canonicalIDs = summaries.map { WorkoutDocumentID.canonicalString(from: $0.id) ?? $0.id }
        let keepIDs = Set(canonicalIDs)
        let batch = db.batch()

        for document in existing.documents where !keepIDs.contains(document.documentID) {
            batch.deleteDocument(document.reference)
        }

        for (documentID, summary) in zip(canonicalIDs, summaries) {
            batch.setData(workoutSummaryData(summary), forDocument: collection.document(documentID), merge: true)
        }

        try await batch.commit()
    }

    private func publicProfileDocument(userId: String) -> DocumentReference {
        db.collection("users")
            .document(userId)
            .collection("public_profile")
            .document("current")
    }

    private func statsDocument(userId: String) -> DocumentReference {
        db.collection("users")
            .document(userId)
            .collection("profile_stats")
            .document("current")
    }

    private func parseIdentity(userId: String, data: [String: Any]) -> ProfileUserIdentity? {
        guard intValue(for: "identityPolicyVersion", in: data) == PublicClimberIdentity.policyVersion,
              timestampValue(for: "identityChangedAt", in: data) != nil else {
            return nil
        }
        let resolvedUserId = stringValue(for: "userId", in: data) ?? userId
        let identity = PublicClimberIdentity.resolve(
            userId: resolvedUserId,
            storedDisplayName: stringValue(for: "displayName", in: data),
            storedPhotoURL: stringValue(for: "photoURL", in: data).flatMap(URL.init(string:))
        )

        return ProfileUserIdentity(
            userId: resolvedUserId,
            displayName: identity.displayName,
            photoURL: identity.photoURL,
            age: intValue(for: "age", in: data),
            gender: stringValue(for: "gender", in: data).flatMap(ProfileGender.init(rawValue:)),
            weightKg: doubleValue(for: "weight_kg", in: data),
            heightCm: doubleValue(for: "height_cm", in: data),
            locationCity: stringValue(for: "location_city", in: data),
            locationCountryCode: stringValue(for: "location_country", in: data),
            locationRegionCode: stringValue(for: "location_region", in: data),
            joinedAt: timestampValue(for: "joined_at", in: data)
        )
    }

    private func parseStats(_ data: [String: Any]) -> ProfileStatsSnapshot {
        ProfileStatsSnapshot(
            totalClimbsCompleted: intValue(for: "total_climbs_completed", in: data) ?? 0,
            totalFirstAscents: intValue(for: "total_first_ascents", in: data) ?? 0,
            achievementCounts: ProfileAchievementCounts(statsDocument: data),
            mostCompletedClimbId: nonEmptyStringValue(for: "most_completed_climb_id", in: data),
            currentStreakWeeks: intValue(for: "current_streak_weeks", in: data) ?? 0,
            bestStreakWeeks: intValue(for: "best_streak_weeks", in: data) ?? 0,
            prMostSteps: intValue(for: "pr_most_steps", in: data) ?? 0,
            prLongestClimbSeconds: intValue(for: "pr_longest_climb_seconds", in: data) ?? 0,
            prHighestSPM: doubleValue(for: "pr_highest_spm", in: data) ?? 0,
            lifetimeTotalSteps: intValue(for: "lifetime_total_steps", in: data) ?? 0,
            lifetimeDurationSeconds: intValue(for: "lifetime_duration_seconds", in: data) ?? 0,
            totalClimbs: intValue(for: "total_climbs", in: data) ?? 0,
            averageStepsPerMinute: doubleValue(for: "average_steps_per_minute", in: data) ?? 0,
            // The rules already keep a hidden climber's heart rate off the document; reading
            // through the switch too means no stale copy can ever render.
            heartRate: ProfileHeartRateVisibility.isPublic(stored: data[Self.heartRatePublicField])
                ? ProfileHeartRateSummary(
                    averageBpm: intValue(for: "average_heart_rate_bpm", in: data),
                    maxBpm: intValue(for: "max_heart_rate_bpm", in: data)
                )
                : nil
        )
    }

    private func parseAchievement(
        id: String,
        data: [String: Any]
    ) -> ProfileAchievementRecord? {
        guard let typeRawValue = stringValue(for: "type", in: data),
              let type = ProfileAchievementType(rawValue: typeRawValue),
              let earnedAt = timestampValue(for: "earnedAt", in: data) else {
            return nil
        }

        return ProfileAchievementRecord(
            id: id,
            type: type,
            scope: nonEmptyStringValue(for: "scope", in: data)
                .flatMap(ProfileAchievementScope.init(rawValue:)) ??
                (type == .firstAscent ? .climb : .global),
            metric: nonEmptyStringValue(for: "metric", in: data)
                .flatMap(ProfileAchievementMetric.init(rawValue:)),
            climbId: nonEmptyStringValue(for: "climbId", in: data),
            periodKey: nonEmptyStringValue(for: "periodKey", in: data),
            periodStartAt: timestampValue(for: "periodStartAt", in: data),
            periodEndAt: timestampValue(for: "periodEndAt", in: data),
            earnedAt: earnedAt,
            rank: intValue(for: "rank", in: data),
            value: intValue(for: "value", in: data),
            valueUnit: nonEmptyStringValue(for: "valueUnit", in: data)
        )
    }

    private func parseWorkoutSummary(
        id: String,
        data: [String: Any]
    ) -> ProfileWorkoutSummary? {
        guard let name = stringValue(for: "name", in: data),
              let startedAt = timestampValue(for: "startedAt", in: data),
              let sourceRawValue = stringValue(for: "source", in: data),
              let source = WorkoutSource(rawValue: sourceRawValue) else {
            return nil
        }

        return ProfileWorkoutSummary(
            id: id,
            name: name,
            startedAt: startedAt,
            durationSeconds: doubleValue(for: "durationSeconds", in: data) ?? 0,
            steps: intValue(for: "steps", in: data) ?? 0,
            source: source,
            climbId: nonEmptyStringValue(for: "climbId", in: data),
            climbTier: nonEmptyStringValue(for: "climbTier", in: data).flatMap(ClimbTier.init(rawValue:)),
            climbCompletionStatus: nonEmptyStringValue(for: "climbCompletionStatus", in: data).flatMap(ClimbAttemptStatus.init(rawValue:)),
            climbCompletionDurationSeconds: intValue(for: "climbCompletionDurationSeconds", in: data)
        )
    }

    private func workoutSummaryData(_ summary: ProfileWorkoutSummary) -> [String: Any] {
        var data: [String: Any] = [
            "name": summary.name,
            "startedAt": Timestamp(date: summary.startedAt),
            "durationSeconds": summary.durationSeconds,
            "steps": summary.steps,
            "source": summary.source.rawValue,
            "lastUpdated": FieldValue.serverTimestamp()
        ]

        if let climbId = summary.climbId {
            data["climbId"] = climbId
        }
        if let climbTier = summary.climbTier {
            data["climbTier"] = climbTier.rawValue
        }
        if let climbCompletionStatus = summary.climbCompletionStatus {
            data["climbCompletionStatus"] = climbCompletionStatus.rawValue
        }
        if let climbCompletionDurationSeconds = summary.climbCompletionDurationSeconds {
            data["climbCompletionDurationSeconds"] = climbCompletionDurationSeconds
        }

        return data
    }

    private func stringValue(for key: String, in data: [String: Any]) -> String? {
        data[key] as? String
    }

    private func nonEmptyStringValue(for key: String, in data: [String: Any]) -> String? {
        guard let value = stringValue(for: key, in: data)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    private func intValue(for key: String, in data: [String: Any]) -> Int? {
        if let value = data[key] as? Int { return value }
        if let value = data[key] as? Int64 { return Int(value) }
        if let value = data[key] as? Double { return Int(value) }
        if let value = data[key] as? NSNumber { return value.intValue }
        return nil
    }

    private func doubleValue(for key: String, in data: [String: Any]) -> Double? {
        if let value = data[key] as? Double { return value }
        if let value = data[key] as? Int { return Double(value) }
        if let value = data[key] as? Int64 { return Double(value) }
        if let value = data[key] as? NSNumber { return value.doubleValue }
        return nil
    }

    private func timestampValue(for key: String, in data: [String: Any]) -> Date? {
        if let timestamp = data[key] as? Timestamp {
            return timestamp.dateValue()
        }
        if let date = data[key] as? Date {
            return date
        }
        return nil
    }
}
