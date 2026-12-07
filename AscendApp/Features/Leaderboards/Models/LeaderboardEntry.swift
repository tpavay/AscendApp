import Foundation

struct LeaderboardEntry: Identifiable, Equatable, Sendable {
    let id: String
    let userId: String
    let unresolvedIdentity: UnresolvedUserIdentity
    /// Standard competition rank ("1, 2, 2, 4") — tied entries share a rank.
    let rank: Int
    let value: Double
    let formattedValue: String
    let isCurrentUser: Bool
    /// Whether at least one other entry shares this rank.
    let isTied: Bool
    /// How the climbs behind this row were recorded: live, imported or typed in. Nil where the
    /// row is not built from a period's workouts, such as a frozen past board that stored none.
    let origin: ClimbOrigin?

    init(
        userId: String,
        displayName: String,
        photoURL: URL? = nil,
        rank: Int,
        value: Double,
        formattedValue: String,
        isCurrentUser: Bool = false,
        isTied: Bool = false,
        origin: ClimbOrigin? = nil
    ) {
        self.id = userId
        self.userId = userId
        self.unresolvedIdentity = UnresolvedUserIdentity(
            displayName: displayName,
            photoURL: photoURL
        )
        self.rank = rank
        self.value = value
        self.formattedValue = formattedValue
        self.isCurrentUser = isCurrentUser
        self.isTied = isTied
        self.origin = origin
    }

    init(
        userId: String,
        unresolvedIdentity: UnresolvedUserIdentity,
        rank: Int,
        value: Double,
        formattedValue: String,
        isCurrentUser: Bool = false,
        isTied: Bool = false,
        origin: ClimbOrigin? = nil
    ) {
        self.id = userId
        self.userId = userId
        self.unresolvedIdentity = unresolvedIdentity
        self.rank = rank
        self.value = value
        self.formattedValue = formattedValue
        self.isCurrentUser = isCurrentUser
        self.isTied = isTied
        self.origin = origin
    }

    /// A copy carrying a refreshed profile identity. Every ranking field is preserved:
    /// a profile edit must never move the climber's rank or drop their tie marker.
    /// A nil `displayName` keeps the published identity: the signed-in account
    /// has no name to offer yet, which is not the same as being renamed to one.
    func withProfile(displayName: String?, photoURL: URL?) -> LeaderboardEntry {
        LeaderboardEntry(
            userId: userId,
            unresolvedIdentity: unresolvedIdentity
                .applyingOverrides(displayName: displayName, photoURL: nil)
                .replacingPhotoURL(photoURL),
            rank: rank,
            value: value,
            formattedValue: formattedValue,
            isCurrentUser: isCurrentUser,
            isTied: isTied,
            origin: origin
        )
    }
}

struct FirestoreLeaderboardStats: Equatable, Sendable {
    let userId: String
    let unresolvedIdentity: UnresolvedUserIdentity
    let identityPolicyVersion: Int
    let identityChangedAt: Date
    let timeFrame: String
    let schemaVersion: Int
    let periodKey: String
    let periodStartAt: Date
    let totalSteps: Int
    let totalFloors: Double
    let totalWorkouts: Int
    let totalDuration: Double
    let stepsPerMinute: Double
    /// How many of `totalWorkouts` were typed in. The server counts them from the same workouts as
    /// the totals, and a row written before it did reads as live. `nil` when the totals are the
    /// device's own overlay and nothing says which climbs are behind them.
    let typedWorkouts: Int?
    /// How many of `totalWorkouts` were imported from Apple Health. Read with `typedWorkouts`, and
    /// `nil` on the same terms.
    let importedWorkouts: Int?
    let lastUpdated: Date
    let age: Int?
    let weightKg: Double?
    let locationCity: String?
    let locationCountry: String?
    let locationRegion: String?

    init(
        userId: String,
        displayName: String,
        photoURL: String? = nil,
        identityPolicyVersion: Int = PublicClimberIdentity.policyVersion,
        identityChangedAt: Date = .distantPast,
        timeFrame: String,
        schemaVersion: Int,
        periodKey: String,
        periodStartAt: Date,
        totalSteps: Int,
        totalFloors: Double,
        totalWorkouts: Int,
        totalDuration: Double,
        stepsPerMinute: Double,
        typedWorkouts: Int? = 0,
        importedWorkouts: Int? = 0,
        lastUpdated: Date,
        age: Int? = nil,
        weightKg: Double? = nil,
        locationCity: String? = nil,
        locationCountry: String? = nil,
        locationRegion: String? = nil
    ) {
        self.userId = userId
        self.unresolvedIdentity = UnresolvedUserIdentity(
            displayName: displayName,
            photoURL: photoURL.flatMap(URL.init(string:))
        )
        self.identityPolicyVersion = identityPolicyVersion
        self.identityChangedAt = identityChangedAt
        self.timeFrame = timeFrame
        self.schemaVersion = schemaVersion
        self.periodKey = periodKey
        self.periodStartAt = periodStartAt
        self.totalSteps = totalSteps
        self.totalFloors = totalFloors
        self.totalWorkouts = totalWorkouts
        self.totalDuration = totalDuration
        self.stepsPerMinute = stepsPerMinute
        self.typedWorkouts = typedWorkouts
        self.importedWorkouts = importedWorkouts
        self.lastUpdated = lastUpdated
        self.age = age
        self.weightKg = weightKg
        self.locationCity = locationCity
        self.locationCountry = locationCountry
        self.locationRegion = locationRegion
    }

    init(
        userId: String,
        unresolvedIdentity: UnresolvedUserIdentity,
        identityPolicyVersion: Int = PublicClimberIdentity.policyVersion,
        identityChangedAt: Date = .distantPast,
        timeFrame: String,
        schemaVersion: Int,
        periodKey: String,
        periodStartAt: Date,
        totalSteps: Int,
        totalFloors: Double,
        totalWorkouts: Int,
        totalDuration: Double,
        stepsPerMinute: Double,
        typedWorkouts: Int? = 0,
        importedWorkouts: Int? = 0,
        lastUpdated: Date,
        age: Int? = nil,
        weightKg: Double? = nil,
        locationCity: String? = nil,
        locationCountry: String? = nil,
        locationRegion: String? = nil
    ) {
        self.userId = userId
        self.unresolvedIdentity = unresolvedIdentity
        self.identityPolicyVersion = identityPolicyVersion
        self.identityChangedAt = identityChangedAt
        self.timeFrame = timeFrame
        self.schemaVersion = schemaVersion
        self.periodKey = periodKey
        self.periodStartAt = periodStartAt
        self.totalSteps = totalSteps
        self.totalFloors = totalFloors
        self.totalWorkouts = totalWorkouts
        self.totalDuration = totalDuration
        self.stepsPerMinute = stepsPerMinute
        self.typedWorkouts = typedWorkouts
        self.importedWorkouts = importedWorkouts
        self.lastUpdated = lastUpdated
        self.age = age
        self.weightKg = weightKg
        self.locationCity = locationCity
        self.locationCountry = locationCountry
        self.locationRegion = locationRegion
    }

    /// What a row's source icon reads: one typed climb in the period makes the row typed, because
    /// a row is only as measured as its least measured climb, and one imported climb makes it a
    /// Health row. No icon when the climbs are unknown.
    var origin: ClimbOrigin? {
        guard let typedWorkouts else { return nil }
        if typedWorkouts > 0 { return .manual }
        return (importedWorkouts ?? 0) > 0 ? .healthImport : .live
    }

    /// The published typed count, while it still describes these totals. Once the device's own
    /// totals have moved past the published row, which climbs are behind them is not known.
    func publishedTypedWorkouts(describingSteps steps: Int, workouts: Int) -> Int? {
        steps == totalSteps && workouts == totalWorkouts ? typedWorkouts : nil
    }

    /// The published imported count, on the same terms as `publishedTypedWorkouts`.
    func publishedImportedWorkouts(describingSteps steps: Int, workouts: Int) -> Int? {
        steps == totalSteps && workouts == totalWorkouts ? importedWorkouts : nil
    }

    func identityApplyingOverrides(
        displayName: String?,
        photoURL: String?
    ) -> UnresolvedUserIdentity {
        unresolvedIdentity.applyingOverrides(
            displayName: displayName,
            photoURL: photoURL.flatMap(URL.init(string:))
        )
    }

    func value(for metric: LeaderboardMetric) -> Double {
        switch metric {
        case .climb:
            return Double(totalSteps)
        case .workouts:
            return Double(totalWorkouts)
        case .duration:
            return totalDuration
        case .pace:
            return stepsPerMinute
        }
    }
}
