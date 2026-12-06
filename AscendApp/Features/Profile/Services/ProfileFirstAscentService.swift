import Foundation

final class ProfileFirstAscentService: Sendable {
    static let shared = ProfileFirstAscentService()

    private let liveReplayService: any LiveReplayLeaderboardServicing

    init(liveReplayService: any LiveReplayLeaderboardServicing = LiveReplayLeaderboardService.shared) {
        self.liveReplayService = liveReplayService
    }

    /// Every claimed First Ascent in one read, keyed by `LiveReplayLeaderboardContext.contextKey`.
    /// `nil` when the read failed, so a caller can tell "nobody holds one" from "could not look".
    ///
    /// The comparison screen needs only how many a climber holds, which one query over the
    /// `live_climb` boards answers; the scan below reads one board per climb, 80 round trips in a row.
    func loadFirstAscentClaims() async -> [String: LiveReplayFirstAscent]? {
        try? await liveReplayService.fetchLiveClimbFirstAscents()
    }

    /// The First Ascents `userId` holds, from claims read by `loadFirstAscentClaims`.
    /// Pure, so a catalogue change re-derives it without another read.
    func heldFirstAscents(
        userId: String,
        climbs: [Climb],
        claims: [String: LiveReplayFirstAscent]
    ) -> [ProfileFirstAscentSummary] {
        var held: [ProfileFirstAscentSummary] = []
        for climb in climbs where Self.isScanned(climb) {
            let context = LiveReplayLeaderboardContext.liveClimb(
                climbId: climb.id,
                targetSteps: climb.referenceStepCount
            )
            guard let firstAscent = claims[context.contextKey], firstAscent.userId == userId else {
                continue
            }
            held.append(Self.heldSummary(climb: climb, firstAscent: firstAscent))
        }
        return held.sorted(by: firstAscentSort)
    }

    func loadFirstAscentSummaries(
        userId: String,
        climbs: [Climb],
        openLimit: Int = 4
    ) async -> (held: [ProfileFirstAscentSummary], open: [ProfileFirstAscentSummary]) {
        var held: [ProfileFirstAscentSummary] = []
        var open: [ProfileFirstAscentSummary] = []

        // A retired climb still answers who took it first, so held ascents survive
        // curation. Only a raceable climb can offer an unclaimed slot.
        for climb in climbs where Self.isScanned(climb) {
            let context = LiveReplayLeaderboardContext.liveClimb(
                climbId: climb.id,
                targetSteps: climb.referenceStepCount
            )

            guard let summary = try? await liveReplayService.fetchSummary(context: context) else {
                continue
            }

            if let firstAscent = summary.firstAscent {
                if firstAscent.userId == userId {
                    held.append(Self.heldSummary(climb: climb, firstAscent: firstAscent))
                }
            } else if climb.isAvailable, isClaimableOpenFirstAscent(summary), open.count < openLimit {
                open.append(
                    ProfileFirstAscentSummary(
                        climbId: climb.id,
                        climbName: climb.name,
                        locationText: climb.displayLocation,
                        tier: climb.tier,
                        targetSteps: climb.referenceStepCount,
                        kind: .open
                    )
                )
            }
        }

        return (
            held.sorted(by: firstAscentSort),
            open.sorted { $0.targetSteps < $1.targetSteps }
        )
    }

    private static func isScanned(_ climb: Climb) -> Bool {
        climb.isAvailable || climb.releaseState == .hidden
    }

    private static func heldSummary(
        climb: Climb,
        firstAscent: LiveReplayFirstAscent
    ) -> ProfileFirstAscentSummary {
        ProfileFirstAscentSummary(
            climbId: climb.id,
            climbName: climb.name,
            locationText: climb.displayLocation,
            tier: climb.tier,
            targetSteps: climb.referenceStepCount,
            kind: .held(claimedAt: firstAscent.completedAt)
        )
    }

    private func firstAscentSort(
        lhs: ProfileFirstAscentSummary,
        rhs: ProfileFirstAscentSummary
    ) -> Bool {
        switch (lhs.kind, rhs.kind) {
        case (.held(let lhsDate), .held(let rhsDate)):
            lhsDate > rhsDate
        default:
            lhs.climbName < rhs.climbName
        }
    }

    private func isClaimableOpenFirstAscent(_ summary: LiveReplayLeaderboardSummary) -> Bool {
        summary.updatedAt != nil && summary.completedCount == 0
    }
}
