import Foundation

protocol LiveReplayLeaderboardRepository: Sendable {
    /// Marks the start of a live session, ahead of its first `fetchWindow`.
    ///
    /// What a repository remembers about the signed-in climber's own rows is
    /// true for the length of one session and no longer - the attempt that just
    /// ended publishes a new one - so a session on the same board must not
    /// inherit the last one's answers.
    func beginLiveSession() async

    /// How many distinct climbers have completed each landmark, keyed by climb id,
    /// from the `live_climb` board roots. One bounded read over the catalog-sized
    /// contexts, so every marker on the globe can carry its count without a read
    /// per pin. A landmark with no board is absent, which reads as zero.
    func fetchLiveClimbCompletedClimberCounts() async throws -> [String: Int]

    /// The claimed First Ascent of every `live_climb` board, keyed by board document id
    /// (`LiveReplayLeaderboardContext.contextKey`), from the same one query as the counts above.
    /// A board nobody has claimed is absent. It answers what `fetchSummary(...).firstAscent`
    /// answers for each board, without a read per climb.
    func fetchLiveClimbFirstAscents() async throws -> [String: LiveReplayFirstAscent]

    func fetchSummary(
        context: LiveReplayLeaderboardContext
    ) async throws -> LiveReplayLeaderboardSummary

    func fetchCompletionRank(
        context: LiveReplayLeaderboardContext,
        completionDurationSeconds: TimeInterval,
        finalSteps: Int
    ) async throws -> LiveReplayCompletionRank

    func fetchCompletionRankSnapshot(
        context: LiveReplayLeaderboardContext,
        workoutId: String
    ) async throws -> LiveReplayCompletionRankSnapshot?

    func fetchPublishStatus(
        workoutId: String
    ) async throws -> LiveReplayPublishStatus?

    func fetchCurrentUserBestCompletion(
        context: LiveReplayLeaderboardContext
    ) async throws -> LiveReplayCurrentUserCompletion?

    func fetchCurrentUserFinisherStatus(
        context: LiveReplayLeaderboardContext
    ) async throws -> LiveReplayFinisherStatus?

    func fetchCompletionLeaderboard(
        context: LiveReplayLeaderboardContext,
        limit: Int,
        cursor: LiveReplayCompletionLeaderboardCursor?,
        forceRefresh: Bool
    ) async throws -> LiveReplayCompletionLeaderboard

    func fetchWindow(
        context: LiveReplayLeaderboardContext,
        bucketIndex: Int,
        currentSteps: Int,
        rowsAhead: Int,
        rowsBehind: Int
    ) async throws -> LiveReplayLeaderboardWindow
}

extension LiveReplayLeaderboardRepository {
    func fetchCompletionLeaderboard(
        context: LiveReplayLeaderboardContext,
        limit: Int
    ) async throws -> LiveReplayCompletionLeaderboard {
        try await fetchCompletionLeaderboard(
            context: context,
            limit: limit,
            cursor: nil,
            forceRefresh: false
        )
    }

    func fetchCompletionLeaderboard(
        context: LiveReplayLeaderboardContext,
        limit: Int,
        cursor: LiveReplayCompletionLeaderboardCursor?
    ) async throws -> LiveReplayCompletionLeaderboard {
        try await fetchCompletionLeaderboard(
            context: context,
            limit: limit,
            cursor: cursor,
            forceRefresh: false
        )
    }
}
