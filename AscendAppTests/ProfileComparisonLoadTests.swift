import Foundation
import Testing
@testable import AscendApp

/// The comparison screen used to wait on about 160 serial reads, almost none of them drawn.
/// These pin the load that replaced it: one batched First Ascent read, the profile published the
/// moment its bundle lands, and no network read repeated by a restart that changes nothing.
@MainActor
struct ProfileComparisonLoadTests {
    private static let otherUserId = "other-climber"

    // MARK: - First Ascent claims: one read, same answer as the scan

    @Test
    func heldFirstAscentsComeFromOneBatchedReadNotOneReadPerClimb() async {
        let climbs = (0..<80).map { Self.climb(id: "climb-\($0)") }
        let service = StubLiveReplayLeaderboardService()
        service.firstAscentsByContextKey = Self.claims(
            [("climb-3", Self.otherUserId), ("climb-41", Self.otherUserId), ("climb-7", "someone-else")],
            climbs: climbs
        )
        let firstAscents = ProfileFirstAscentService(liveReplayService: service)

        let claims = await firstAscents.loadFirstAscentClaims()
        let held = firstAscents.heldFirstAscents(
            userId: Self.otherUserId,
            climbs: climbs,
            claims: claims ?? [:]
        )

        #expect(Set(held.map(\.climbId)) == ["climb-3", "climb-41"])
        #expect(service.firstAscentsFetchCount == 1)
        #expect(service.summaryFetchCount == 0)
    }

    @Test
    func theBatchedReadHoldsTheSameFirstAscentsTheScanDid() async {
        let climbs = (0..<12).map { Self.climb(id: "climb-\($0)") }
        let claimedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let firstAscent = LiveReplayFirstAscent(
            userId: Self.otherUserId,
            displayName: "Other",
            avatarToken: "",
            photoURL: nil,
            completedAt: claimedAt
        )
        let service = StubLiveReplayLeaderboardService(
            summary: LiveReplayLeaderboardSummary(
                totalClimbers: 3,
                completedCount: 3,
                personalBestDurationSeconds: nil,
                firstAscent: firstAscent,
                updatedAt: claimedAt
            )
        )
        service.firstAscentsByContextKey = Dictionary(
            uniqueKeysWithValues: climbs.map {
                (Self.contextKey(for: $0), firstAscent)
            }
        )
        let firstAscents = ProfileFirstAscentService(liveReplayService: service)

        let scanned = await firstAscents.loadFirstAscentSummaries(userId: Self.otherUserId, climbs: climbs)
        let batched = firstAscents.heldFirstAscents(
            userId: Self.otherUserId,
            climbs: climbs,
            claims: await firstAscents.loadFirstAscentClaims() ?? [:]
        )

        #expect(batched.count == 12)
        #expect(batched == scanned.held)
    }

    @Test
    func aClimbOutsideTheScannedCatalogueIsNotCounted() {
        let live = Self.climb(id: "live")
        let hidden = Self.climb(id: "hidden", releaseState: .hidden)
        let comingSoon = Self.climb(id: "soon", releaseState: .comingSoon)
        let climbs = [live, hidden, comingSoon]
        let claims = Self.claims(
            [("live", Self.otherUserId), ("hidden", Self.otherUserId), ("soon", Self.otherUserId)],
            climbs: climbs
        )

        let held = ProfileFirstAscentService(liveReplayService: StubLiveReplayLeaderboardService())
            .heldFirstAscents(userId: Self.otherUserId, climbs: climbs, claims: claims)

        // A retired climb still answers who took it first; a coming-soon one has no board to read.
        #expect(Set(held.map(\.climbId)) == ["live", "hidden"])
    }

    // MARK: - The other climber's load

    @Test
    func theProfilePublishesAsSoonAsItsBundleLandsAndTheFirstAscentCountFillsInAfter() async throws {
        let climbs = [Self.climb(id: "climb-a"), Self.climb(id: "climb-b")]
        let service = StubLiveReplayLeaderboardService()
        service.firstAscentsFetchDelaySeconds = 0.6
        service.firstAscentsByContextKey = Self.claims(
            [("climb-a", Self.otherUserId), ("climb-b", Self.otherUserId)],
            climbs: climbs
        )
        let viewModel = Self.viewModel(remote: FakeProfileRemote(), liveReplay: service)

        let load = Task {
            await viewModel.loadOtherUser(
                userId: Self.otherUserId,
                initialIdentity: Self.initialIdentity,
                climbs: climbs,
                taskKey: "other-0"
            )
        }
        try await Self.waitUntil { viewModel.otherUserSnapshot != nil }

        // The skeleton is gone while the First Ascent read is still out.
        #expect(viewModel.otherUserSnapshot?.firstAscentsHeld.isEmpty == true)
        #expect(!load.isCancelled)

        await load.value
        #expect(viewModel.otherUserSnapshot?.firstAscentsHeld.count == 2)
        #expect(viewModel.errorMessage == nil)
    }

    @Test
    func aFirstAscentReadThatFailsLeavesTheProfileDrawnWithNoError() async {
        let service = StubLiveReplayLeaderboardService()
        service.firstAscentsFetchFailure = URLError(.notConnectedToInternet)
        let viewModel = Self.viewModel(remote: FakeProfileRemote(), liveReplay: service)

        await viewModel.loadOtherUser(
            userId: Self.otherUserId,
            initialIdentity: Self.initialIdentity,
            climbs: [Self.climb(id: "climb-a")],
            taskKey: "other-0"
        )

        #expect(viewModel.otherUserSnapshot != nil)
        #expect(viewModel.otherUserSnapshot?.firstAscentsHeld.isEmpty == true)
        #expect(viewModel.errorMessage == nil)
        #expect(!viewModel.isLoading)
    }

    @Test
    func aBundleThatFailsStillReportsTheErrorAndKeepsTheLadderUnreadable() async {
        let remote = FakeProfileRemote(bundleFailure: URLError(.cannotConnectToHost))
        let viewModel = Self.viewModel(remote: remote, liveReplay: StubLiveReplayLeaderboardService())

        await viewModel.loadOtherUser(
            userId: Self.otherUserId,
            initialIdentity: Self.initialIdentity,
            climbs: [],
            taskKey: "other-0"
        )

        #expect(viewModel.errorMessage == "Couldn't load this profile right now.")
        #expect(viewModel.otherUserSnapshot != nil)
        #expect(!viewModel.isLoading)
    }

    @Test
    func aRestartThatOnlyChangesTheCatalogueReadsNothingAgain() async {
        let climbs = [Self.climb(id: "climb-a")]
        let service = StubLiveReplayLeaderboardService()
        service.firstAscentsByContextKey = Self.claims([("climb-a", Self.otherUserId)], climbs: climbs)
        let remote = FakeProfileRemote()
        let viewModel = Self.viewModel(remote: remote, liveReplay: service)

        await viewModel.loadOtherUser(
            userId: Self.otherUserId,
            initialIdentity: Self.initialIdentity,
            climbs: [],
            taskKey: "\(Self.otherUserId)-0"
        )
        #expect(viewModel.otherUserSnapshot?.firstAscentsHeld.isEmpty == true)

        // The catalogue refreshed: the same climber, now with the climb in it.
        await viewModel.loadOtherUser(
            userId: Self.otherUserId,
            initialIdentity: Self.initialIdentity,
            climbs: climbs,
            taskKey: "\(Self.otherUserId)-1"
        )

        #expect(await remote.bundleFetchCount == 1)
        #expect(service.firstAscentsFetchCount == 1)
        #expect(viewModel.otherUserSnapshot?.firstAscentsHeld.count == 1)
    }

    @Test
    func aLoadThatIsCancelledIsNotPaintedAsAFailureAndRunsAgain() async throws {
        let remote = FakeProfileRemote(bundleDelaySeconds: 30)
        let viewModel = Self.viewModel(remote: remote, liveReplay: StubLiveReplayLeaderboardService())

        let interrupted = Task {
            await viewModel.loadOtherUser(
                userId: Self.otherUserId,
                initialIdentity: Self.initialIdentity,
                climbs: [],
                taskKey: "other-0"
            )
        }
        try await Self.waitUntil { await remote.bundleFetchCount == 1 }
        interrupted.cancel()
        await interrupted.value

        #expect(viewModel.errorMessage == nil)
        #expect(viewModel.otherUserSnapshot == nil)
        #expect(!viewModel.isLoading)

        await remote.setBundleDelay(nil)
        await viewModel.loadOtherUser(
            userId: Self.otherUserId,
            initialIdentity: Self.initialIdentity,
            climbs: [],
            taskKey: "other-0"
        )
        #expect(viewModel.otherUserSnapshot != nil)
    }

    @Test
    func aSupersededLoadWhoseBundleLandsLateDoesNotOverwriteTheNewerLoad() async throws {
        let climbs = [Self.climb(id: "climb-a")]
        let service = StubLiveReplayLeaderboardService()
        service.firstAscentsByContextKey = Self.claims([("climb-a", Self.otherUserId)], climbs: climbs)
        let remote = FakeProfileRemote(bundleDelaySeconds: 0.5, bundleIgnoresCancellation: true)
        let viewModel = Self.viewModel(remote: remote, liveReplay: service)

        let superseded = Task {
            await viewModel.loadOtherUser(
                userId: Self.otherUserId,
                initialIdentity: Self.initialIdentity,
                climbs: [],
                taskKey: "\(Self.otherUserId)-0"
            )
        }
        try await Self.waitUntil { await remote.bundleFetchCount == 1 }
        superseded.cancel()

        // The catalogue refreshed while the first bundle read was still out.
        await remote.setBundleDelay(nil)
        await viewModel.loadOtherUser(
            userId: Self.otherUserId,
            initialIdentity: Self.initialIdentity,
            climbs: climbs,
            taskKey: "\(Self.otherUserId)-1"
        )
        #expect(viewModel.otherUserSnapshot?.firstAscentsHeld.count == 1)

        await superseded.value
        #expect(viewModel.otherUserSnapshot?.firstAscentsHeld.count == 1)
        #expect(viewModel.errorMessage == nil)
        #expect(!viewModel.isLoading)
    }

    // MARK: - The viewer's load

    @Test
    func theViewerLoadReadsNoStandingsAndNoFirstAscents() async {
        let service = StubLiveReplayLeaderboardService()
        let viewModel = Self.viewModel(remote: FakeProfileRemote(), liveReplay: service)

        await viewModel.loadViewerComparisonSupport(
            userId: "viewer",
            displayName: "Viewer",
            photoURL: nil,
            joinedAt: nil,
            taskKey: "comparison-viewer-viewer"
        )

        #expect(viewModel.hasLoadedOwnIdentity)
        #expect(viewModel.standings.isEmpty)
        #expect(service.firstAscentsFetchCount == 0)
        #expect(service.summaryFetchCount == 0)
    }

    @Test
    func theViewerLoadRunsOnceForTheSameKey() async {
        let remote = FakeProfileRemote()
        let viewModel = Self.viewModel(remote: remote, liveReplay: StubLiveReplayLeaderboardService())

        for _ in 0..<3 {
            await viewModel.loadViewerComparisonSupport(
                userId: "viewer",
                displayName: "Viewer",
                photoURL: nil,
                joinedAt: nil,
                taskKey: "comparison-viewer-viewer"
            )
        }

        #expect(await remote.achievementFetchCount == 1)
    }

    // MARK: - Fixtures

    private static var initialIdentity: ResolvedUserIdentity {
        ResolvedUserIdentity.Resolver.resolve(
            userId: otherUserId,
            displayName: "Other Climber",
            photoURL: nil,
            isCurrentUser: false,
            blockedUserIds: [],
            isBlockListHydrated: true
        )
    }

    private static func viewModel(
        remote: FakeProfileRemote,
        liveReplay: StubLiveReplayLeaderboardService
    ) -> ProfileScreenViewModel {
        ProfileScreenViewModel(
            profileRepository: remote,
            firstAscentService: ProfileFirstAscentService(liveReplayService: liveReplay),
            storedOwnProfileLoader: { _ in nil }
        )
    }

    private static func contextKey(for climb: Climb) -> String {
        LiveReplayLeaderboardContext.liveClimb(
            climbId: climb.id,
            targetSteps: climb.referenceStepCount
        ).contextKey
    }

    private static func claims(
        _ pairs: [(climbId: String, userId: String)],
        climbs: [Climb]
    ) -> [String: LiveReplayFirstAscent] {
        var result: [String: LiveReplayFirstAscent] = [:]
        for pair in pairs {
            guard let climb = climbs.first(where: { $0.id == pair.climbId }) else { continue }
            result[contextKey(for: climb)] = LiveReplayFirstAscent(
                userId: pair.userId,
                displayName: "Climber",
                avatarToken: "",
                photoURL: nil,
                completedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
        }
        return result
    }

    private static func waitUntil(
        timeoutSeconds: Double = 5,
        _ condition: () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(timeoutSeconds)
        while await !condition() {
            if ContinuousClock.now > deadline {
                Issue.record("Timed out waiting for the load")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func climb(
        id: String,
        releaseState: ClimbReleaseState = .available
    ) -> Climb {
        Climb(
            id: id,
            name: id,
            city: "City",
            country: "Country",
            continent: "Continent",
            latitude: 0,
            longitude: 0,
            totalHeightMeters: 100,
            totalHeightFeet: 328,
            realClimbableHeightMeters: nil,
            realClimbableHeightFeet: nil,
            totalSteps: 550,
            realStairCount: nil,
            calculatedFloors: 28,
            category: "tower",
            tier: .gold,
            tags: [],
            funFact: "Fact",
            sourceURL: "https://example.com",
            imageSetVersion: 1,
            releaseState: releaseState
        )
    }
}

private actor FakeProfileRemote: ProfileRemoteReading {
    private(set) var bundleFetchCount = 0
    private(set) var achievementFetchCount = 0
    private let bundleFailure: (any Error)?
    private var bundleDelaySeconds: Double?
    private let bundleIgnoresCancellation: Bool

    init(
        bundleFailure: (any Error)? = nil,
        bundleDelaySeconds: Double? = nil,
        bundleIgnoresCancellation: Bool = false
    ) {
        self.bundleFailure = bundleFailure
        self.bundleDelaySeconds = bundleDelaySeconds
        self.bundleIgnoresCancellation = bundleIgnoresCancellation
    }

    func setBundleDelay(_ seconds: Double?) {
        bundleDelaySeconds = seconds
    }

    func fetchRemoteBundle(userId: String) async throws -> ProfileRemoteBundle {
        bundleFetchCount += 1
        if let bundleDelaySeconds {
            if bundleIgnoresCancellation {
                // Firestore finishes a read its Swift task no longer wants.
                await Task.detached { try? await Task.sleep(for: .seconds(bundleDelaySeconds)) }.value
            } else {
                try await Task.sleep(for: .seconds(bundleDelaySeconds))
            }
        }
        if let bundleFailure {
            throw bundleFailure
        }
        return .empty
    }

    func fetchAchievements(userId: String) async throws -> [ProfileAchievementRecord] {
        achievementFetchCount += 1
        return []
    }

    func fetchStats(userId: String) async throws -> ProfileStatsSnapshot? {
        nil
    }
}
