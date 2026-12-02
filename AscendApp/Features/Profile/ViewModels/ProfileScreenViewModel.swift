import Foundation
import Observation
import SwiftData

@MainActor
@Observable
final class ProfileScreenViewModel {
    var standings: [ProfileStanding] = []
    /// Unreadable until a load says otherwise: nothing has been read yet, and a zero here would
    /// be a claim about a climber's record rather than an absence of one.
    var achievements: ProfileAchievementLadder = .unreadable
    var firstAscentsHeld: [ProfileFirstAscentSummary] = []
    var openFirstAscents: [ProfileFirstAscentSummary] = []
    var otherUserSnapshot: ProfileSnapshot?
    var errorMessage: String?
    var isLoading = false

    var hasLoadedOwnIdentity: Bool {
        ownIdentity != nil
    }

    private let profileRepository: any ProfileRemoteReading
    private let standingService: ProfileStandingService
    private let firstAscentService: ProfileFirstAscentService
    private let storedOwnProfileLoader: @Sendable (String) async -> UserDisplayNameData?
    private var ownIdentity: ProfileUserIdentity?
    private var otherUserIdentity: ProfileUserIdentity?
    private var lastLoadedOwnKey: String?
    private var lastLoadedOtherKey: String?
    /// What the network already answered for the climber on screen, so a restart that only
    /// changes how the answer is drawn (the catalogue refreshed) never reads it again.
    private var cachedBundle: (userId: String, bundle: ProfileRemoteBundle)?
    private var cachedFirstAscentClaims: (userId: String, claims: [String: LiveReplayFirstAscent])?

    init(
        profileRepository: any ProfileRemoteReading = ProfileRepository.shared,
        standingService: ProfileStandingService = .shared,
        firstAscentService: ProfileFirstAscentService = .shared,
        storedOwnProfileLoader: @escaping @Sendable (String) async -> UserDisplayNameData? = { userId in
            try? await UserDataRepository.shared.getUserFromFirestore(userId: userId)
        }
    ) {
        self.profileRepository = profileRepository
        self.standingService = standingService
        self.firstAscentService = firstAscentService
        self.storedOwnProfileLoader = storedOwnProfileLoader
    }

    func loadOwnSupport(
        userId: String,
        displayName: String,
        photoURL: URL?,
        joinedAt: Date?,
        climbs: [Climb],
        modelContext: ModelContext,
        taskKey: String,
        forceRefresh: Bool = false
    ) async {
        guard forceRefresh || lastLoadedOwnKey != taskKey else { return }
        lastLoadedOwnKey = taskKey
        errorMessage = nil

        ownIdentity = await loadOwnIdentity(
            userId: userId,
            displayName: displayName,
            photoURL: photoURL,
            joinedAt: joinedAt
        )

        async let loadedAchievements = loadAchievements(userId: userId)
        async let firstAscentSummaries = firstAscentService.loadFirstAscentSummaries(
            userId: userId,
            climbs: climbs
        )

        standings = await standingService.loadOwnStandings(
            userId: userId,
            modelContext: modelContext
        )
        achievements = await loadedAchievements
        let summaries = await firstAscentSummaries
        firstAscentsHeld = summaries.held
        openFirstAscents = summaries.open
    }

    /// What the comparison needs of the viewer from the cloud: their stored identity and their
    /// achievement ladder, read together. The viewer's standings and First Ascent scan are
    /// left to the own profile, the only screen that draws them.
    func loadViewerComparisonSupport(
        userId: String,
        displayName: String,
        photoURL: URL?,
        joinedAt: Date?,
        taskKey: String
    ) async {
        guard lastLoadedOwnKey != taskKey else { return }
        lastLoadedOwnKey = taskKey

        async let loadedAchievements = loadAchievements(userId: userId)
        ownIdentity = await loadOwnIdentity(
            userId: userId,
            displayName: displayName,
            photoURL: photoURL,
            joinedAt: joinedAt
        )
        achievements = await loadedAchievements
    }

    /// Loads the other climber for the comparison.
    ///
    /// The profile bundle is the content the screen draws, so the snapshot is published the
    /// moment it arrives. The First Ascent count is one batched read started beside it and is
    /// filled in when it lands, so it can be slow without holding the skeleton up.
    func loadOtherUser(
        userId: String,
        initialIdentity: ResolvedUserIdentity,
        climbs: [Climb],
        taskKey: String
    ) async {
        guard lastLoadedOtherKey != taskKey else { return }
        lastLoadedOtherKey = taskKey
        isLoading = true
        errorMessage = nil
        let seedIdentity = Self.initialOtherUserIdentity(
            userId: userId,
            initialIdentity: initialIdentity
        )
        // A hidden climber contributes no presentation values either, so an empty
        // remote field falls through to the stable UID-derived handle instead of
        // adopting the placeholder label as if it were an account name.
        let fallbackDisplayName = initialIdentity.isHidden ? "" : initialIdentity.displayName
        let fallbackPhotoURL = initialIdentity.isHidden ? nil : initialIdentity.photoURL
        otherUserIdentity = seedIdentity

        async let firstAscentClaims = loadFirstAscentClaims(userId: userId)

        do {
            let bundle = try await loadRemoteBundle(userId: userId)
            guard !Task.isCancelled else {
                abandonCancelledOtherUserLoad(taskKey: taskKey)
                return
            }
            publishOtherUser(
                userId: userId,
                bundle: bundle,
                held: [],
                seedIdentity: seedIdentity,
                fallbackDisplayName: fallbackDisplayName,
                fallbackPhotoURL: fallbackPhotoURL,
                climbs: climbs
            )
            isLoading = false

            // A claim read that failed leaves the count at zero, as an unreadable scan did.
            if let claims = await firstAscentClaims, !Task.isCancelled {
                let held = firstAscentService.heldFirstAscents(
                    userId: userId,
                    climbs: climbs,
                    claims: claims
                )
                guard !held.isEmpty else { return }
                publishOtherUser(
                    userId: userId,
                    bundle: bundle,
                    held: held,
                    seedIdentity: seedIdentity,
                    fallbackDisplayName: fallbackDisplayName,
                    fallbackPhotoURL: fallbackPhotoURL,
                    climbs: climbs
                )
            }
        } catch {
            if Task.isCancelled {
                // A restart is not a failed load: leave the screen as it is and let the next run
                // answer, rather than painting an error over a profile that was only interrupted.
                abandonCancelledOtherUserLoad(taskKey: taskKey)
                return
            }
            errorMessage = "Couldn't load this profile right now."
            otherUserIdentity = seedIdentity
            otherUserSnapshot = ProfileSnapshotBuilder.makeRemoteSnapshot(
                demographics: otherUserDemographics(userId: userId),
                stats: .empty,
                // Nobody read this climber's ladder, so it must not report zeroes: the
                // comparison would ghost badges they may well hold.
                achievements: .unreadable,
                standings: [],
                workoutSummaries: [],
                firstAscentsHeld: [],
                openFirstAscents: [],
                climbs: climbs
            )
            isLoading = false
        }
    }

    private func abandonCancelledOtherUserLoad(taskKey: String) {
        guard lastLoadedOtherKey == taskKey else { return }
        lastLoadedOtherKey = nil
        isLoading = false
    }

    private func loadRemoteBundle(userId: String) async throws -> ProfileRemoteBundle {
        if let cachedBundle, cachedBundle.userId == userId {
            return cachedBundle.bundle
        }
        let bundle = try await profileRepository.fetchRemoteBundle(userId: userId)
        cachedBundle = (userId, bundle)
        return bundle
    }

    private func loadFirstAscentClaims(userId: String) async -> [String: LiveReplayFirstAscent]? {
        if let cachedFirstAscentClaims, cachedFirstAscentClaims.userId == userId {
            return cachedFirstAscentClaims.claims
        }
        guard let claims = await firstAscentService.loadFirstAscentClaims() else { return nil }
        cachedFirstAscentClaims = (userId, claims)
        return claims
    }

    private func publishOtherUser(
        userId: String,
        bundle: ProfileRemoteBundle,
        held: [ProfileFirstAscentSummary],
        seedIdentity: ProfileUserIdentity?,
        fallbackDisplayName: String,
        fallbackPhotoURL: URL?,
        climbs: [Climb]
    ) {
        // Another climber's titles come only from their achievement records, which only the
        // finalizer writes. The banded `profile_stats` counters are owner-writable, so falling
        // back to them let anyone show other climbers a CHAMPION count they never earned;
        // no records read back is a measured zero.
        let achievements = ProfileAchievementLadder(records: bundle.achievements)
        let fallbackStats = Self.fallbackStatsSnapshot(
            summaries: bundle.workoutSummaries,
            firstAscentCount: held.count,
            achievementCounts: achievements.counts
        )
        let stats = Self.mergedStats(remote: bundle.stats, fallback: fallbackStats)
        otherUserIdentity = (bundle.identity ?? seedIdentity)?
            .applyingPresentationFallback(
                displayName: fallbackDisplayName,
                photoURL: fallbackPhotoURL
            )

        // Standings are not drawn by the comparison, so they are not read for it.
        otherUserSnapshot = ProfileSnapshotBuilder.makeRemoteSnapshot(
            demographics: otherUserDemographics(userId: userId),
            stats: stats,
            achievements: achievements,
            standings: [],
            workoutSummaries: bundle.workoutSummaries,
            firstAscentsHeld: held,
            openFirstAscents: [],
            climbs: climbs
        )
    }

    /// Pre-populates the screen from the identity it was navigated with.
    ///
    /// That identity is already resolved, so no raw name or photo has to travel
    /// with the navigation. A hidden climber seeds nothing at all: the screen
    /// keeps rendering the placeholder it arrived with until the remote profile
    /// loads and can be moderated on its own terms.
    nonisolated static func initialOtherUserIdentity(
        userId: String,
        initialIdentity: ResolvedUserIdentity
    ) -> ProfileUserIdentity? {
        guard !initialIdentity.isHidden else { return nil }

        return ProfileUserIdentity(
            userId: userId,
            displayName: initialIdentity.displayName,
            photoURL: initialIdentity.photoURL
        )
    }

    func ownDemographics(
        userId: String,
        displayName: String,
        photoURL: URL?,
        joinedAt: Date?
    ) -> ProfileDemographicsSnapshot {
        ownProfileIdentity(
            userId: userId,
            displayName: displayName,
            photoURL: photoURL,
            joinedAt: joinedAt
        ).demographicsSnapshot
    }

    func resolvedOwnIdentity(
        using moderationStore: ModerationStore,
        userId: String,
        displayName: String,
        photoURL: URL?,
        joinedAt: Date?
    ) -> ResolvedUserIdentity {
        moderationStore.moderate(
            ownProfileIdentity(
                userId: userId,
                displayName: displayName,
                photoURL: photoURL,
                joinedAt: joinedAt
            ),
            isCurrentUser: true
        )
    }

    func otherUserDemographics(userId: String) -> ProfileDemographicsSnapshot {
        otherUserIdentity?.demographicsSnapshot ??
            ProfileDemographicsSnapshot(userId: userId)
    }

    func resolvedOtherIdentity(
        using moderationStore: ModerationStore,
        fallback: ResolvedUserIdentity
    ) -> ResolvedUserIdentity {
        guard let otherUserIdentity else {
            return fallback
        }

        return moderationStore.moderate(
            otherUserIdentity,
            isCurrentUser: false
        )
    }

    /// Prefers the finalized records - they carry the exact finishing rank of every period -
    /// and falls back to the banded `profile_stats` counters only when none arrived. The
    /// fallback ladder can prove no exact placement, so it withholds those badges.
    private func loadAchievements(userId: String) async -> ProfileAchievementLadder {
        do {
            let records = try await profileRepository.fetchAchievements(userId: userId)
            if !records.isEmpty {
                return ProfileAchievementLadder(records: records)
            }

            let stats = try await profileRepository.fetchStats(userId: userId)
            return ProfileAchievementLadder(bandedCounters: stats?.achievementCounts ?? .zero)
        } catch {
            return .unreadable
        }
    }

    private func loadOwnIdentity(
        userId: String,
        displayName: String,
        photoURL: URL?,
        joinedAt: Date?
    ) async -> ProfileUserIdentity {
        let storedProfile = await storedOwnProfileLoader(userId)
        let storedDisplayName = storedProfile?.resolvedDisplayName
        let resolvedDisplayName: String
        if let storedDisplayName, !storedDisplayName.isEmpty {
            resolvedDisplayName = storedDisplayName
        } else {
            resolvedDisplayName = displayName
        }

        return ProfileUserIdentity(
            userId: userId,
            displayName: resolvedDisplayName,
            photoURL: storedProfile?.profilePictureURL.flatMap(URL.init(string:)) ?? photoURL,
            age: storedProfile?.age,
            gender: storedProfile?.gender.flatMap(ProfileGender.init(rawValue:)),
            weightKg: storedProfile?.weightKg,
            heightCm: storedProfile?.heightCm,
            locationCity: storedProfile?.locationCity,
            locationCountryCode: storedProfile?.locationCountry,
            locationRegionCode: storedProfile?.locationRegion,
            joinedAt: storedProfile?.joinedAt ?? joinedAt
        )
    }

    private func ownProfileIdentity(
        userId: String,
        displayName: String,
        photoURL: URL?,
        joinedAt: Date?
    ) -> ProfileUserIdentity {
        if let ownIdentity {
            return ownIdentity.applyingPresentationFallback(
                displayName: displayName,
                photoURL: photoURL,
                joinedAt: joinedAt
            )
        }

        return ProfileUserIdentity(
            userId: userId,
            displayName: displayName,
            photoURL: photoURL,
            joinedAt: joinedAt
        )
    }

    static func fallbackStatsSnapshot(
        summaries: [ProfileWorkoutSummary],
        firstAscentCount: Int,
        achievementCounts: ProfileAchievementCounts
    ) -> ProfileStatsSnapshot {
        let lifetimeTotalSteps = summaries.reduce(0) { $0 + $1.steps }
        let lifetimeDurationSeconds = Int(summaries.reduce(0.0) { $0 + $1.durationSeconds }.rounded())
        let completedClimbIds = Set(summaries.filter(\.isCompletedClimb).compactMap(\.climbId))
        let measured = summaries.filter { !$0.isMissingSteps }
        let measuredSeconds = Int(measured.reduce(0.0) { $0 + $1.durationSeconds }.rounded())

        return ProfileStatsSnapshot(
            totalClimbsCompleted: completedClimbIds.count,
            totalFirstAscents: firstAscentCount,
            achievementCounts: achievementCounts,
            mostCompletedClimbId: nil,
            currentStreakWeeks: 0,
            bestStreakWeeks: 0,
            prMostSteps: summaries.map(\.steps).max() ?? 0,
            prLongestClimbSeconds: Int((measured.map(\.durationSeconds).max() ?? 0).rounded()),
            prHighestSPM: bestSPM(from: summaries),
            lifetimeTotalSteps: lifetimeTotalSteps,
            lifetimeDurationSeconds: lifetimeDurationSeconds,
            totalClimbs: summaries.count,
            averageStepsPerMinute: measuredSeconds > 0
                ? Double(lifetimeTotalSteps) / (Double(measuredSeconds) / 60.0)
                : 0
        )
    }

    static func mergedStats(
        remote: ProfileStatsSnapshot?,
        fallback: ProfileStatsSnapshot
    ) -> ProfileStatsSnapshot {
        guard var remote else { return fallback }

        if remote.lifetimeTotalSteps == 0 && fallback.lifetimeTotalSteps > 0 {
            remote.lifetimeTotalSteps = fallback.lifetimeTotalSteps
        }
        if remote.lifetimeDurationSeconds == 0 && fallback.lifetimeDurationSeconds > 0 {
            remote.lifetimeDurationSeconds = fallback.lifetimeDurationSeconds
        }
        if remote.totalClimbs == 0 && fallback.totalClimbs > 0 {
            remote.totalClimbs = fallback.totalClimbs
        }
        if remote.averageStepsPerMinute == 0 && fallback.averageStepsPerMinute > 0 {
            remote.averageStepsPerMinute = fallback.averageStepsPerMinute
        }
        if remote.totalClimbsCompleted == 0 && fallback.totalClimbsCompleted > 0 {
            remote.totalClimbsCompleted = fallback.totalClimbsCompleted
        }
        if remote.prMostSteps == 0 && fallback.prMostSteps > 0 {
            remote.prMostSteps = fallback.prMostSteps
        }
        if remote.prLongestClimbSeconds == 0 && fallback.prLongestClimbSeconds > 0 {
            remote.prLongestClimbSeconds = fallback.prLongestClimbSeconds
        }
        if remote.prHighestSPM == 0 && fallback.prHighestSPM > 0 {
            remote.prHighestSPM = fallback.prHighestSPM
        }

        return remote
    }

    private static func bestSPM(from summaries: [ProfileWorkoutSummary]) -> Double {
        summaries
            .filter { $0.durationSeconds > 0 }
            .map { Double($0.steps) / ($0.durationSeconds / 60.0) }
            .max() ?? 0
    }
}
