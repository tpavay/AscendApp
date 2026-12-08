import FirebaseAuth
import Foundation
import Observation
import SwiftData
import UIKit

enum LiveClimbSessionPhase: Equatable {
    case idle
    case recording
    case saving
    case saved(ClimbAttemptStatus)
    case failed(String)
}

enum LiveClimbSessionError: LocalizedError {
    case noStepsRecorded

    var errorDescription: String? {
        switch self {
        case .noStepsRecorded:
            return "No steps were recorded for this attempt."
        }
    }
}

struct LiveStepSyncPrompt: Identifiable, Equatable {
    let id = UUID()
    let detectedSteps: Int
    let gapDuration: TimeInterval
    let interruptionCount: Int
}

struct LiveStepSyncConfirmation: Identifiable, Equatable {
    let id = UUID()
    let correctedSteps: Int
}

enum LiveClimbSessionMode: Equatable {
    case liveClimb(Climb)
    case justClimb(JustClimbGoal)

    var climb: Climb? {
        switch self {
        case .liveClimb(let climb):
            return climb
        case .justClimb:
            return nil
        }
    }

    var justClimbGoal: JustClimbGoal? {
        switch self {
        case .liveClimb:
            return nil
        case .justClimb(let goal):
            return goal
        }
    }

    var draftKind: ActiveHeadphoneWorkoutDraftKind {
        switch self {
        case .liveClimb:
            return .liveClimb
        case .justClimb:
            return .justClimb
        }
    }

    var title: String {
        switch self {
        case .liveClimb(let climb):
            return climb.name
        case .justClimb(let goal):
            return goal.title
        }
    }

    var subtitle: String {
        switch self {
        case .liveClimb(let climb):
            return climb.displayLocation
        case .justClimb(let goal):
            return goal.subtitle
        }
    }

    var targetStepCount: Int? {
        switch self {
        case .liveClimb(let climb):
            return climb.referenceStepCount
        case .justClimb(let goal):
            return goal.targetStepCount
        }
    }

    var targetDuration: TimeInterval? {
        switch self {
        case .liveClimb:
            return nil
        case .justClimb(let goal):
            return goal.targetDuration
        }
    }

    var motionTargetStepCount: Int? {
        targetStepCount
    }

    var workoutName: String {
        switch self {
        case .liveClimb(let climb):
            return "\(climb.name) Live Climb"
        case .justClimb:
            return "Just Climb"
        }
    }

    var trackingMode: HeadphoneMotionWorkoutTrackingMode {
        switch self {
        case .liveClimb:
            return .liveClimb
        case .justClimb:
            return .justClimb
        }
    }

    func replayContext(progressScaleSteps: Int) -> LiveReplayLeaderboardContext {
        let targetSteps = max(targetStepCount ?? progressScaleSteps, 1)

        switch self {
        case .liveClimb(let climb):
            return .liveClimb(
                climbId: climb.id,
                targetSteps: targetSteps
            )
        case .justClimb(let goal):
            return .justClimbGlobal(targetSteps: targetSteps, raceGoal: goal.raceGoal)
        }
    }

    var liveActivityClimbID: String {
        switch self {
        case .liveClimb(let climb):
            return climb.id
        case .justClimb:
            return "just-climb"
        }
    }

    var isLandmarkClimb: Bool {
        switch self {
        case .liveClimb:
            return true
        case .justClimb:
            return false
        }
    }
}

@MainActor
@Observable
final class LiveClimbSessionViewModel {
    let mode: LiveClimbSessionMode
    /// How the live screen draws this session, kept here so every way back into it draws the same:
    /// the screen reads it from here on every pass and holds no copy of its own. A landmark climb
    /// is always Classic; Ascend Mountain only ever presents a Just Climb.
    let experience: JustClimbExperience
    let motionSession: any HeadphoneMotionSessionServicing
    let analyticsEntryPoint: LiveClimbAnalyticsEvent.EntryPoint
    let liveActivitySessionID: String
    /// The landmark cut-out the Just Me tab reveals as the climb progresses, once its image is
    /// in hand. Nil for an open Just Climb, for a climb whose catalog entry has none, and - for a
    /// climb that has one - while the image is still loading or after it failed to: the tab
    /// shows its photo layout until then, so the climb is never blocked or blank, and switches
    /// when the image arrives without touching the session.
    private(set) var progressArtwork: LoadedClimbProgressArtwork?
    /// The catalog's description of the cut-out still to be loaded, when there is one.
    private let pendingProgressArtwork: ClimbProgressArtwork?
    private let progressImageRepository: any ClimbProgressImageRepository

    private let climbService: ClimbService
    private let settingsManager: SettingsManager
    private let leaderboardService: LiveReplayLeaderboardServicing
    private let liveActivityManager: LiveClimbActivityManager
    private let backgroundSessionService: any LiveClimbBackgroundSessionControlling
    /// Whether the countdown started the workout session, so an abandoned countdown stops it.
    private var didPrepareBackgroundSession = false
    private let heartRateRecorder: LiveHeartRateRecorder
    private let rawCaptureRepository: any StepAccuracyRawCaptureStorageRepositoryProtocol
    /// Resolves the signed-in climber's uid for a step-accuracy raw capture upload. Injectable
    /// the same way `now` is, so the upload path is testable without a live Firebase session;
    /// production always takes the default.
    private let currentUserId: () -> String?
    private let featureFlags: RemoteFeatureFlagStore
    private let now: () -> Date
    /// Read once per session. `leaderboardRows` is rebuilt on every step and
    /// elapsed tick, so the climber's name cannot be resolved from the cache
    /// inside it.
    private let currentUserDisplayName = UserDataRepository.shared.getCachedDisplayName()

    private(set) var phase: LiveClimbSessionPhase = .idle
    private(set) var recordedResult: HeadphoneMotionSessionResult?
    private(set) var savedWorkout: Workout?
    private(set) var leaderboardSummary: LiveReplayLeaderboardSummary = .empty
    private(set) var leaderboardWindow: LiveReplayLeaderboardWindow?
    private(set) var leaderboardFetchFailed = false
    private(set) var stepSyncPrompt: LiveStepSyncPrompt?
    private(set) var stepSyncConfirmation: LiveStepSyncConfirmation?

    let heartRateMonitor: HeartRateMonitorService
    private(set) var heartRateZoneProfile = HeartRateZoneProfile(age: nil)

    private var hasSavedSession = false
    private var stepTimelineRecorder: LiveClimbStepTimelineRecorder
    /// Trailing-window cadence behind the Just Me pace card's CURRENT number; `LiveClimbPaceWindow`
    /// states the rules. Fed by the same samples as `stepTimelineRecorder` and reset with it.
    private var paceWindow = LiveClimbPaceWindow()
    private var isLeaderboardRefreshInFlight = false
    /// Whether the leaderboard service has been told this session started. Done
    /// on the first window refresh rather than in `start`, so it is ordered
    /// ahead of that refresh instead of racing it through a detached task.
    private var hasBegunLeaderboardSession = false
    /// Whether the server has answered with a summary at all, which is not the same
    /// question as whether its count is zero: a climb nobody has finished answers
    /// zero forever, and re-asking it every tick would be a per-second read.
    private var hasFetchedLeaderboardSummary = false
    /// When the unanswered summary may be asked for again. An absolute date rather
    /// than a counter, so a flaky connection is paced by the clock instead of by how
    /// often the session happens to tick, and stamped when an attempt resolves rather
    /// than when it started - a read that hangs longer than the interval would
    /// otherwise leave the next tick already eligible.
    private var nextLeaderboardSummaryAttemptAt: Date?
    private let leaderboardSummaryRetryInterval: TimeInterval = 5
    /// The count's own lane. It is not awaited by the refresh that starts it and it
    /// holds no part of the window path's in-flight slot, so a summary read that
    /// stalls cannot delay, skip or starve a single refresh of the race rows. Doubles
    /// as the single-in-flight guard: a non-nil task is an attempt already running.
    @ObservationIgnored private(set) var leaderboardSummaryFetchTask: Task<Void, Never>?
    private var lastExhaustedLeaderboardWindowRefreshAt: Date?
    private var lastPeriodicLeaderboardWindowRefreshAt: Date?
    private var promptedStepSyncInterruptionCounts: Set<Int> = []
    private var skippedStepSyncInterruptionCounts: Set<Int> = []
    private let stepSyncPromptMinimumGapDuration: TimeInterval = 20
    /// The in-flight step-accuracy raw capture upload, if the retention trigger fired. Held the
    /// same way `leaderboardSummaryFetchTask` is - fire-and-forget for production, but an
    /// awaitable handle for tests to settle on deterministically instead of polling.
    @ObservationIgnored private(set) var rawCaptureUploadTask: Task<Void, Never>?
    /// The one writer of this session's draft, shared with every other mode
    /// (`docs/headphone-session-recovery.md`). It owns the cadence, the device diagnostics, the
    /// loud failure path and the server heartbeat; this view model only describes its state.
    let checkpointer: HeadphoneSessionCheckpointer
    private var activeDraft: ActiveHeadphoneWorkoutDraft? {
        checkpointer.activeDraft
    }
    /// Whether this session was built from a draft a previous process left behind.
    private let isResumedFromDraft: Bool
    /// Shown over a session resumed after the process died: how long nothing was counted and
    /// the two ways to settle it. Nil for a fresh session, and cleared once the climber answers.
    private(set) var resumeNotice: HeadphoneSessionResumeNotice?
    /// Captured once, when recording actually begins - the headphone that drove step detection
    /// for a session with no mid-climb change. A save-time-only read would misattribute exactly
    /// the climbs this pair exists to explain: one where headphones disconnected or switched
    /// mid-climb, whose save-time read reports whatever was connected at the end.
    private var headphoneRouteAtStart: HeadphoneAudioRouteSnapshot?
    /// What the pre-countdown probe saw, kept for the climb's diagnostics. Nil for a session that
    /// resumed after the app was killed, which reopens without a countdown.
    private(set) var presenceProbe: HeadphoneMotionPresenceProbeResult?
    /// The server's headphone check mode when the countdown began. Nil for a resumed session, for
    /// the same reason.
    private(set) var presenceGateMode: HeadphonePresenceGateMode?

    init(
        climb: Climb,
        analyticsEntryPoint: LiveClimbAnalyticsEvent.EntryPoint = .unknown,
        motionSession: any HeadphoneMotionSessionServicing = HeadphoneMotionSessionService(),
        climbService: ClimbService = .shared,
        settingsManager: SettingsManager = .shared,
        leaderboardService: LiveReplayLeaderboardServicing = LiveReplayLeaderboardService.shared,
        liveActivityManager: LiveClimbActivityManager = .shared,
        backgroundSessionService: any LiveClimbBackgroundSessionControlling = LiveClimbBackgroundSessionService.shared,
        draftStore: ActiveHeadphoneWorkoutDraftStore = ActiveHeadphoneWorkoutDraftStore(),
        heartRateRecorder: LiveHeartRateRecorder = LiveHeartRateRecorder(),
        heartRateMonitor: HeartRateMonitorService = .shared,
        rawCaptureRepository: any StepAccuracyRawCaptureStorageRepositoryProtocol =
            StepAccuracyRawCaptureStorageRepository.shared,
        currentUserId: @escaping () -> String? = { Auth.auth().currentUser?.uid },
        featureFlags: RemoteFeatureFlagStore = .shared,
        liveActivitySessionID: String = UUID().uuidString,
        recoveredDraft: ActiveHeadphoneWorkoutDraft? = nil,
        resumeNotice: HeadphoneSessionResumeNotice? = nil,
        checkpointer: HeadphoneSessionCheckpointer? = nil,
        progressImageRepository: any ClimbProgressImageRepository = StorageClimbProgressImageRepository.shared,
        now: @escaping () -> Date = Date.init
    ) {
        self.mode = .liveClimb(climb)
        self.experience = .classic
        self.progressArtwork = nil
        self.pendingProgressArtwork = climb.progressArtwork.flatMap { $0.isUsable(forClimbID: climb.id) ? $0 : nil }
        self.progressImageRepository = progressImageRepository
        self.analyticsEntryPoint = analyticsEntryPoint
        self.liveActivitySessionID = liveActivitySessionID
        self.motionSession = motionSession
        self.climbService = climbService
        self.settingsManager = settingsManager
        self.leaderboardService = leaderboardService
        self.liveActivityManager = liveActivityManager
        self.backgroundSessionService = backgroundSessionService
        self.heartRateRecorder = heartRateRecorder
        self.heartRateMonitor = heartRateMonitor
        self.rawCaptureRepository = rawCaptureRepository
        self.currentUserId = currentUserId
        self.featureFlags = featureFlags
        let resolvedCheckpointer = checkpointer ?? HeadphoneSessionCheckpointer(
            draftStore: draftStore,
            backgroundSession: backgroundSessionService,
            featureFlags: featureFlags
        )
        resolvedCheckpointer.adopt(recoveredDraft)
        self.checkpointer = resolvedCheckpointer
        self.isResumedFromDraft = recoveredDraft != nil
        self.resumeNotice = resumeNotice
        self.now = now
        heartRateRecorder.restore(samples: recoveredDraft?.heartRateSamples ?? [])
        self.stepTimelineRecorder = LiveClimbStepTimelineRecorder(intervalSeconds: 10)
        self.motionSession.setStepSampleHandler { [weak self] sample in
            self?.recordLiveStepSample(sample)
        }
    }

    init(
        justClimbGoal: JustClimbGoal,
        experience: JustClimbExperience = .classic,
        analyticsEntryPoint: LiveClimbAnalyticsEvent.EntryPoint = .unknown,
        motionSession: any HeadphoneMotionSessionServicing = HeadphoneMotionSessionService(),
        climbService: ClimbService = .shared,
        settingsManager: SettingsManager = .shared,
        leaderboardService: LiveReplayLeaderboardServicing = LiveReplayLeaderboardService.shared,
        liveActivityManager: LiveClimbActivityManager = .shared,
        backgroundSessionService: any LiveClimbBackgroundSessionControlling = LiveClimbBackgroundSessionService.shared,
        draftStore: ActiveHeadphoneWorkoutDraftStore = ActiveHeadphoneWorkoutDraftStore(),
        heartRateRecorder: LiveHeartRateRecorder = LiveHeartRateRecorder(),
        heartRateMonitor: HeartRateMonitorService = .shared,
        rawCaptureRepository: any StepAccuracyRawCaptureStorageRepositoryProtocol =
            StepAccuracyRawCaptureStorageRepository.shared,
        currentUserId: @escaping () -> String? = { Auth.auth().currentUser?.uid },
        featureFlags: RemoteFeatureFlagStore = .shared,
        liveActivitySessionID: String = UUID().uuidString,
        recoveredDraft: ActiveHeadphoneWorkoutDraft? = nil,
        resumeNotice: HeadphoneSessionResumeNotice? = nil,
        checkpointer: HeadphoneSessionCheckpointer? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.mode = .justClimb(justClimbGoal)
        self.experience = experience
        self.progressArtwork = nil
        self.pendingProgressArtwork = nil
        self.progressImageRepository = StorageClimbProgressImageRepository.shared
        self.analyticsEntryPoint = analyticsEntryPoint
        self.liveActivitySessionID = liveActivitySessionID
        self.motionSession = motionSession
        self.climbService = climbService
        self.settingsManager = settingsManager
        self.leaderboardService = leaderboardService
        self.liveActivityManager = liveActivityManager
        self.backgroundSessionService = backgroundSessionService
        self.heartRateRecorder = heartRateRecorder
        self.heartRateMonitor = heartRateMonitor
        self.rawCaptureRepository = rawCaptureRepository
        self.currentUserId = currentUserId
        self.featureFlags = featureFlags
        let resolvedCheckpointer = checkpointer ?? HeadphoneSessionCheckpointer(
            draftStore: draftStore,
            backgroundSession: backgroundSessionService,
            featureFlags: featureFlags
        )
        resolvedCheckpointer.adopt(recoveredDraft)
        self.checkpointer = resolvedCheckpointer
        self.isResumedFromDraft = recoveredDraft != nil
        self.resumeNotice = resumeNotice
        self.now = now
        heartRateRecorder.restore(samples: recoveredDraft?.heartRateSamples ?? [])
        self.stepTimelineRecorder = LiveClimbStepTimelineRecorder(intervalSeconds: 10)
        self.motionSession.setStepSampleHandler { [weak self] sample in
            self?.recordLiveStepSample(sample)
        }
    }

    var totalRecordedSteps: Int {
        let steps = max(motionSession.stepCount, 0)
        guard let targetStepCount = mode.targetStepCount else {
            return steps
        }

        return min(targetStepCount, steps)
    }

    var targetRemainingSteps: Int? {
        mode.motionTargetStepCount
    }

    var totalProgressFraction: Double {
        if let targetStepCount = mode.targetStepCount, targetStepCount > 0 {
            return min(max(Double(totalRecordedSteps) / Double(targetStepCount), 0), 1)
        }

        if let targetDuration = mode.targetDuration, targetDuration > 0 {
            return min(max(displayedDuration / targetDuration, 0), 1)
        }

        return 0
    }

    var totalProgressPercent: Int {
        Int((totalProgressFraction * 100).rounded())
    }

    var displayedDuration: TimeInterval {
        motionSession.duration
    }

    /// Floors climbed so far, converted exactly as `saveWorkout` converts the finished count,
    /// so the figure on screen at the last step is the one the saved workout carries.
    var displayedFloors: Double {
        Workout.stepsToFloors(totalRecordedSteps)
    }

    var estimatedDuration: TimeInterval {
        if let targetDuration = mode.targetDuration {
            return targetDuration
        }

        guard let targetStepCount = mode.targetStepCount else {
            return 0
        }

        let spm = max(settingsManager.effectiveBaseLevelSPM, 1)
        return (Double(targetStepCount) / Double(spm)) * 60
    }

    /// Steps per minute over the trailing `LiveClimbPaceWindow.defaultWindowSeconds`, or
    /// `nil` until the window has run that long; the Just Me CURRENT value.
    var currentStepsPerMinute: Int? {
        paceWindow.currentStepsPerMinute(
            elapsedSeconds: displayedDuration,
            steps: totalRecordedSteps
        )
    }

    /// Steps per minute over the whole climb so far, stated from the start; the Just Me
    /// AVERAGE value.
    var averageStepsPerMinute: Int {
        LiveClimbPaceWindow.averageStepsPerMinute(
            steps: totalRecordedSteps,
            elapsedSeconds: displayedDuration
        )
    }

    var currentPaceDisplay: String {
        currentStepsPerMinute.map { $0.formatted() } ?? "—"
    }

    var averagePaceDisplay: String {
        averageStepsPerMinute.formatted()
    }

    var elapsedClock: String {
        Self.formattedClock(displayedDuration)
    }

    /// The duration-goal hero's denominator - the Just Climb goal formatted with the same
    /// clock shape as `elapsedClock` so the two read as one fraction. `nil` for every other
    /// mode, since only a duration goal has a duration to measure against.
    var targetDurationClock: String? {
        mode.targetDuration.map(Self.formattedClock)
    }

    private static func formattedClock(_ duration: TimeInterval) -> String {
        let totalSeconds = max(Int(duration.rounded(.down)), 0)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            return "\(hours):\(minutes < 10 ? "0" : "")\(minutes):\(seconds < 10 ? "0" : "")\(seconds)"
        }

        return "\(minutes):\(seconds < 10 ? "0" : "")\(seconds)"
    }

    var replayContext: LiveReplayLeaderboardContext {
        mode.replayContext(progressScaleSteps: leaderboardProgressScale)
    }

    var leaderboardRows: [LiveReplayLeaderboardRow] {
        guard let leaderboardWindow else {
            return [
                LiveReplayLeaderboardRow.currentUser(
                    rank: nil,
                    steps: totalRecordedSteps,
                    displayName: currentUserDisplayName
                )
            ]
        }

        return leaderboardWindow.locallyRankedRows(
            currentSteps: totalRecordedSteps,
            currentElapsedSeconds: Int(displayedDuration.rounded(.down)),
            displayName: currentUserDisplayName
        )
    }

    var leaderboardProgressScale: Int {
        max(
            mode.targetStepCount ?? JustClimbGoal.defaultOpenStepScale,
            totalRecordedSteps,
            1
        )
    }

    var leaderboardCurrentProgressFraction: Double {
        let scale = max(leaderboardProgressScale, 1)
        return min(max(Double(totalRecordedSteps) / Double(scale), 0), 1)
    }

    /// Where this climber's previous best on this climb had reached at this
    /// moment, in steps, or nil when they have never finished it.
    ///
    /// The board ranks nothing off that completion, so inside the live row this
    /// is all there is of it: a position for the `BEST` marker. It is never
    /// ranked, never counted in the field size, and never accompanied by a number.
    var previousBestStepsAtBucket: Int? {
        leaderboardWindow?.previousBestStepsAtBucket(
            currentElapsedSeconds: Int(displayedDuration.rounded(.down))
        )
    }

    /// The same position as a fraction of the summit, for the Just Me summit bar.
    var previousBestProgressFraction: Double? {
        guard let previousBestStepsAtBucket,
              previousBestStepsAtBucket > 0,
              let targetSteps = mode.targetStepCount,
              targetSteps > 0 else {
            return nil
        }

        return min(Double(previousBestStepsAtBucket) / Double(targetSteps), 1)
    }

    var leaderboardTotalClimbers: Int {
        max(leaderboardWindow?.totalClimbers ?? 0, leaderboardSummary.totalClimbers)
    }

    var leaderboardCompletedCount: Int {
        leaderboardSummary.completedCount
    }

    /// The field this session's board ranks, for the panel's field-size line, or
    /// nil when nothing on hand measures it.
    ///
    /// Only the server's own finisher count qualifies. The fetched window's total
    /// is a display floor that already counts this climber a second time, and
    /// `leaderboardRows` synthesizes a lone current-user row before the first
    /// fetch - either would have the panel assert a field it does not have. An
    /// open Just Climb races completions, a population no count here measures, so
    /// it names none.
    var leaderboardField: LiveReplayFieldSize? {
        let contextType = replayContext.type
        guard contextType.collapsesRepeatFinishers,
              leaderboardSummary.totalClimbers > 0 else { return nil }

        return LiveReplayFieldSize(
            // The race collapses to one row per climber on every board now, so
            // the ghosts beside this number are people rather than attempts.
            population: .climbers,
            count: leaderboardSummary.totalClimbers
        )
    }

    /// What the live panel and the Live Activity state about where this climber
    /// stands. One answer, so the Lock Screen can never disagree with the panel.
    var leaderboardStanding: LiveReplayLiveStanding {
        // Three states, kept apart to the pixel: no window has answered yet, a
        // window answered but could not count this climber's own history, and a
        // window that counted it. Only the last may draw an ordinal.
        //
        // `??` would collapse the first two into "1st of your 1 climb" - a
        // measurement invented out of not having measured - and the summary
        // cannot stand in for the window either: it reads zero climbers until it
        // first answers, which is not the same statement as nobody else being
        // here.
        guard let window = leaderboardWindow else {
            return .racing(field: leaderboardField, ownClimbs: nil)
        }

        return LiveReplayLiveStanding.resolve(
            field: leaderboardField,
            ownClimbs: window.ownClimbs,
            isSoleClimber: window.isSoleClimber
        )
    }

    /// Where this climber stands, worded exactly as the Lock Screen words it.
    var leaderboardStandingText: LiveClimbStandingText {
        LiveClimbStandingText(
            rank: currentLeaderboardRank,
            rankTotal: leaderboardTotalClimbers,
            standing: leaderboardStanding
        )
    }

    var leaderboardUpdatedElapsedSeconds: Int? {
        leaderboardWindow?.bucketElapsedSeconds
    }

    var currentLeaderboardRank: Int? {
        leaderboardRows.first(where: \.isLiveAttempt)?.rank ?? leaderboardWindow?.currentUserRank
    }

    var currentRankDisplay: String {
        currentLeaderboardRank.map { "#\($0)" } ?? "—"
    }

    var completionLeaderboardRank: Int? {
        leaderboardWindow?.currentUserRank ?? leaderboardRows.first(where: \.isLiveAttempt)?.rank
    }

    var completionLeaderboardTotal: Int? {
        let total = max(leaderboardWindow?.totalClimbers ?? 0, leaderboardSummary.completedCount)
        return total > 0 ? total : nil
    }

    var isRecording: Bool {
        phase == .recording
    }

    /// Loads the climb's cut-out from the climb-image cache, fetching it if it is not there yet.
    /// A failure leaves the photo layout in place; the next call (the session view reappearing)
    /// tries again.
    func loadProgressArtworkIfNeeded() async {
        guard progressArtwork == nil, let pendingProgressArtwork else { return }
        guard let image = await progressImageRepository.image(for: pendingProgressArtwork) else { return }
        progressArtwork = LoadedClimbProgressArtwork(artwork: pendingProgressArtwork, image: image)
    }

    var isActivelyRecording: Bool {
        phase == .recording && motionSession.status.isRecording
    }

    var shouldShowRankedCompletionSummary: Bool {
        guard case .saved(.completed) = phase else { return false }
        return true
    }

    /// Whether the post-climb step-accuracy calibration prompt has anything to offer. True for
    /// any saved session, completed or incomplete/saved-progress alike, whose recorded step count
    /// clears `StepAccuracyCalibrationOfferPolicy.minimumRecordedSteps` - a trivially short save
    /// is noise, not a discrepancy worth reporting.
    var shouldOfferStepAccuracyCalibration: Bool {
        guard let savedWorkout else { return false }
        return StepAccuracyCalibrationOfferPolicy.shouldOffer(recordedSteps: savedWorkout.steps)
    }

    var durationGoalReached: Bool {
        guard let targetDuration = mode.targetDuration,
              targetDuration > 0 else {
            return false
        }

        return displayedDuration >= targetDuration
    }

    var shouldShowTrackingRecoveryStatus: Bool {
        phase == .recording && motionSession.trackingIntegrity.shouldShowRecoveryStatus
    }

    /// Steps stopped because Motion & Fitness is off, not because the headphones dropped out.
    var shouldShowMotionAccessStatus: Bool {
        phase == .recording && motionSession.isMotionAccessDenied
    }

    /// Keeps what the pre-countdown check saw for the climb's diagnostics: the mode the server
    /// asked for, and the probe's result when that mode ran one.
    func recordPresenceCheck(gate: HeadphonePresenceGateMode, probe: HeadphoneMotionPresenceProbeResult?) {
        presenceGateMode = gate
        presenceProbe = probe
        AppDiagnosticsRecorder.shared.record(
            "headphone_presence_checked",
            level: probe?.presence == .noMotion ? .warning : .info,
            details: gate.diagnosticDetails(probe: probe)
        )
    }

    /// Starts the workout session with the countdown rather than at GO.
    ///
    /// The first workout session an install ever starts raises Apple's one-time "Health and
    /// Fitness Data" notice; started here it lands while the climber is still watching the
    /// countdown instead of after they have turned to the machine. A phone locked during the
    /// countdown also keeps running, so recording still starts on time.
    func prepareBackgroundSessionForCountdown() {
        guard phase == .idle, !backgroundSessionService.isRunning else { return }
        backgroundSessionService.start(at: now())
        didPrepareBackgroundSession = true
    }

    /// Stops a workout session the countdown started when the countdown never reaches GO.
    func cancelPreparedBackgroundSession() {
        guard phase == .idle, didPrepareBackgroundSession else { return }
        didPrepareBackgroundSession = false
        backgroundSessionService.stop(at: now())
    }

    var isBusy: Bool {
        phase == .saving
    }

    var discardMessage: String {
        mode.isLandmarkClimb
            ? "This will stop tracking and discard this climb attempt."
            : "This will stop tracking and discard this Just Climb session."
    }

    func start(modelContext: ModelContext) {
        guard phase == .idle else { return }

        let preexistingDraft = activeDraft
        AppDiagnosticsRecorder.shared.record(
            "headphone_session_start_requested",
            details: [
                "kind": mode.draftKind.rawValue,
                "session_id": liveActivitySessionID,
                "resumed_from_draft": preexistingDraft == nil ? "false" : "true"
            ]
        )
        // Strap-on-and-go: reconnect the remembered heart-rate monitor
        // silently, and resolve the climber's zone bands from their profile
        // age. Both are best-effort — the session never waits on them.
        heartRateRecorder.prepareForSession(
            restoring: preexistingDraft?.heartRateSamples ?? []
        )
        Task { [weak self] in
            let profile = await HeartRateZoneProfileResolver.resolve()
            self?.heartRateZoneProfile = profile
        }

        do {
            stepTimelineRecorder.reset()
            paceWindow.reset()
            if let splitCurve = activeDraft?.splitCurve {
                stepTimelineRecorder.restore(curve: splitCurve)
            }
            stepSyncPrompt = nil
            stepSyncConfirmation = nil
            promptedStepSyncInterruptionCounts.removeAll(keepingCapacity: true)
            skippedStepSyncInterruptionCounts.removeAll(keepingCapacity: true)
            if activeDraft == nil {
                stepTimelineRecorder.record(
                    elapsedSeconds: 0,
                    cumulativeSteps: 0,
                    source: .headphoneMotion
                )
                paceWindow.record(elapsedSeconds: 0, steps: 0)
            }

            let draft = try checkpointer.prepareDraftIfNeeded(modelContext: modelContext) {
                makeDraft()
            }
            try motionSession.startRecording(
                targetStepCount: targetRemainingSteps,
                resumeState: draft.resumeState
            )
            if !backgroundSessionService.isRunning {
                backgroundSessionService.start(at: draft.startedAt)
            }
            didPrepareBackgroundSession = false
            phase = .recording
            headphoneRouteAtStart = HeadphoneAudioRouteInspector.currentSnapshot()
            AppDiagnosticsRecorder.shared.record(
                "headphone_session_recording_started",
                details: draft.diagnosticDetails
            )
            switch mode {
            case .liveClimb(let climb):
                TelemetryManager.shared.track(
                    LiveClimbAnalyticsEvent.attemptStarted(
                        climb: climb,
                        entryPoint: analyticsEntryPoint
                    )
                )
            case .justClimb(let goal):
                TelemetryManager.shared.track(
                    WorkoutSessionAnalyticsEvent.justClimbStarted(
                        context: JustClimbAnalyticsContext(
                            goal: goal,
                            entryPoint: analyticsEntryPoint
                        )
                    )
                )
            }
            recordLiveSplitSample()
            checkpointer.checkpoint(makeCheckpointSnapshot(), force: true)
            checkpointer.beginAutomaticCheckpoints { [weak self] in
                guard let self, isActivelyRecording else { return nil }
                recordLiveSplitSample()
                Task { [weak self] in
                    await self?.updateLiveActivity()
                }
                return makeCheckpointSnapshot()
            }
            LiveClimbSessionCoordinator.shared.setActive(self)
            Task { [weak self] in
                await self?.beginLiveActivity()
            }
        } catch {
            checkpointer.discardUnstartedDraft(wasRecovered: preexistingDraft != nil)
            cancelPreparedBackgroundSession()
            phase = .failed(error.localizedDescription)
            AppDiagnosticsRecorder.shared.record(
                "headphone_session_start_failed",
                level: .error,
                details: [
                    "kind": mode.draftKind.rawValue,
                    "session_id": liveActivitySessionID,
                    "error": error.localizedDescription
                ]
            )
        }
    }

    func finishAndSave(
        modelContext: ModelContext,
        reason: HeadphoneMotionSessionStopReason
    ) async {
        guard !hasSavedSession,
              phase == .recording || motionSession.status.isRecording else {
            return
        }

        phase = .saving
        stepSyncPrompt = nil
        AppDiagnosticsRecorder.shared.record(
            "headphone_session_finish_requested",
            details: [
                "kind": mode.draftKind.rawValue,
                "session_id": liveActivitySessionID,
                "reason": reason.rawValue
            ]
        )
        await updateLiveActivity(status: .saving, force: true)
        defer {
            backgroundSessionService.stop()
        }

        do {
            let result = try await motionSession.stopRecording(reason: reason)
            guard result.hasRecordedSteps else {
                throw LiveClimbSessionError.noStepsRecorded
            }

            let finalSplitCurve = stepTimelineRecorder.record(
                elapsedSeconds: Int(result.duration.rounded(.down)),
                cumulativeSteps: result.steps,
                source: .headphoneMotion
            )
            checkpointer.stopAutomaticCheckpoints()
            checkpointer.checkpoint(
                makeCheckpointSnapshot(result: result, splitCurve: finalSplitCurve),
                status: .stopped,
                force: true
            )
            let savedSession = try saveWorkout(
                from: result,
                splitCurve: finalSplitCurve,
                modelContext: modelContext
            )
            savedWorkout = savedSession.workout
            recordedResult = result
            hasSavedSession = true

            let savedStatus = savedSession.attemptStatus
            trackSavedAttempt(result: result, status: savedStatus)
            phase = .saved(savedStatus)
            checkpointer.publishSessionEnd(outcome: .saved)
            checkpointer.clearDraft()
            AppDiagnosticsRecorder.shared.record(
                "headphone_session_saved",
                details: [
                    "kind": mode.draftKind.rawValue,
                    "session_id": liveActivitySessionID,
                    "steps": String(result.steps),
                    "duration_seconds": String(Int(result.duration.rounded(.down))),
                    "status": savedStatus.rawValue
                ]
            )
            await liveActivityManager.end(status: .finished)
            LiveClimbSessionCoordinator.shared.clearIfActive(sessionID: liveActivitySessionID)
        } catch {
            phase = .failed(error.localizedDescription)
            AppDiagnosticsRecorder.shared.record(
                "headphone_session_save_failed",
                level: .error,
                details: [
                    "kind": mode.draftKind.rawValue,
                    "session_id": liveActivitySessionID,
                    "error": error.localizedDescription
                ]
            )
            await liveActivityManager.end(status: .failed)
            LiveClimbSessionCoordinator.shared.clearIfActive(sessionID: liveActivitySessionID)
        }
    }

    func discard(modelContext: ModelContext) async {
        switch mode {
        case .liveClimb(let climb):
            TelemetryManager.shared.track(
                LiveClimbAnalyticsEvent.attemptDiscarded(
                    climb: climb,
                    entryPoint: analyticsEntryPoint,
                    progressFraction: totalProgressFraction
                )
            )
        case .justClimb(let goal):
            TelemetryManager.shared.track(
                WorkoutSessionAnalyticsEvent.justClimbDiscarded(
                    context: JustClimbAnalyticsContext(
                        goal: goal,
                        entryPoint: analyticsEntryPoint
                    ),
                    durationSeconds: Int(displayedDuration.rounded(.down)),
                    steps: totalRecordedSteps,
                    progressFraction: totalProgressFraction
                )
            )
        }

        if motionSession.status.isRecording {
            _ = try? await motionSession.stopRecording(reason: .discarded)
        }
        AppDiagnosticsRecorder.shared.record(
            "headphone_session_discarded",
            details: [
                "kind": mode.draftKind.rawValue,
                "session_id": liveActivitySessionID,
                "steps": String(totalRecordedSteps),
                "duration_seconds": String(Int(displayedDuration.rounded(.down)))
            ]
        )
        backgroundSessionService.stop()
        checkpointer.publishSessionEnd(outcome: .discarded)
        checkpointer.clearDraft()

        await liveActivityManager.end(status: .ended)
        LiveClimbSessionCoordinator.shared.clearIfActive(sessionID: liveActivitySessionID)
    }

    func evaluateStepSyncPrompt() {
        guard phase == .recording,
              stepSyncPrompt == nil,
              motionSession.sampleCount > 0 else {
            return
        }

        guard !motionSession.trackingIntegrity.isCurrentlyUnavailable,
              let resolvedGap = motionSession.lastResolvedTrackingGap,
              resolvedGap.duration >= stepSyncPromptMinimumGapDuration,
              resolvedGap.interruptionCount > 0,
              !promptedStepSyncInterruptionCounts.contains(resolvedGap.interruptionCount),
              !skippedStepSyncInterruptionCounts.contains(resolvedGap.interruptionCount) else {
            return
        }

        promptedStepSyncInterruptionCounts.insert(resolvedGap.interruptionCount)
        stepSyncPrompt = LiveStepSyncPrompt(
            detectedSteps: motionSession.stepCount,
            gapDuration: resolvedGap.duration,
            interruptionCount: resolvedGap.interruptionCount
        )
    }

    func syncCurrentMachineSteps(_ correctedSteps: Int) {
        guard let prompt = stepSyncPrompt else { return }

        guard let correction = motionSession.applyStepCorrection(
            correctedSteps: correctedSteps,
            trackingGapDuration: prompt.gapDuration
        ) else {
            stepSyncPrompt = nil
            return
        }

        _ = stepTimelineRecorder.recordCorrection(correction)
        // The corrected count is a new baseline: a pace read across it would measure the
        // correction, not the climber.
        paceWindow.reset()
        stepSyncPrompt = nil
        stepSyncConfirmation = LiveStepSyncConfirmation(correctedSteps: correction.correctedSteps)

        Task { [weak self] in
            await self?.refreshReplayLeaderboardIfNeeded(force: true)
            await self?.updateLiveActivity(force: true)
        }
    }

    func skipStepSyncPrompt() {
        if let prompt = stepSyncPrompt {
            skippedStepSyncInterruptionCounts.insert(prompt.interruptionCount)
        }
        stepSyncPrompt = nil
    }

    func dismissStepSyncConfirmation() {
        stepSyncConfirmation = nil
    }

    /// Records what the climber's stair-stepper machine displayed against the already-saved
    /// workout, for step-counting algorithm analysis only. Never rewrites `Workout.steps` - the
    /// climb's recorded result stays exactly as tracked.
    func submitStepAccuracyCalibration(machineReportedSteps: Int, modelContext: ModelContext) {
        guard let workout = savedWorkout, machineReportedSteps > 0 else { return }

        let appSteps = workout.steps
        guard var metadata = HeadphoneMotionWorkoutMetadata.decode(from: workout.sourceMetadata) else {
            AppDiagnosticsRecorder.shared.record(
                "step_accuracy_calibration_skipped",
                level: .warning,
                details: [
                    "session_id": liveActivitySessionID,
                    "reason": "source_metadata_undecodable"
                ]
            )
            return
        }
        metadata.applyMachineStepCalibration(machineReportedSteps: machineReportedSteps, appSteps: appSteps)

        guard let jsonString = metadata.jsonString else {
            AppDiagnosticsRecorder.shared.record(
                "step_accuracy_calibration_skipped",
                level: .warning,
                details: [
                    "session_id": liveActivitySessionID,
                    "reason": "source_metadata_unencodable"
                ]
            )
            return
        }

        let leaderboardSnapshotBeforeEdit = LeaderboardWorkoutSnapshot(workout: workout)
        workout.sourceMetadata = jsonString

        do {
            try modelContext.save()
            try WorkoutMutationHandler.shared.workoutsDidChange(
                modelContext: modelContext,
                mutation: .updated(
                    before: leaderboardSnapshotBeforeEdit,
                    after: LeaderboardWorkoutSnapshot(workout: workout)
                ),
                changedWorkouts: [workout]
            )
        } catch {
            AppDiagnosticsRecorder.shared.record(
                "step_accuracy_calibration_save_failed",
                level: .error,
                details: [
                    "session_id": liveActivitySessionID,
                    "error": error.localizedDescription
                ]
            )
            return
        }

        let discrepancyAbs = metadata.stepDiscrepancyAbs ?? abs(appSteps - machineReportedSteps)
        TelemetryManager.shared.track(
            WorkoutStepAccuracyAnalyticsEvent.calibrationSubmitted(
                appSteps: appSteps,
                machineSteps: machineReportedSteps,
                discrepancyAbs: discrepancyAbs,
                discrepancyPercent: metadata.stepDiscrepancyPercent ?? 0
            )
        )

        uploadRawCaptureIfWarranted(
            workout: workout,
            metadata: metadata,
            appSteps: appSteps,
            machineReportedSteps: machineReportedSteps,
            discrepancyAbs: discrepancyAbs
        )
    }

    /// Applies the retention trigger and, only when every gate clears, uploads the climb's
    /// buffered raw motion capture for algorithm debugging. Every other outcome - no calibration,
    /// too small a discrepancy, a headphone dropout during the climb, or
    /// `RemoteFeatureFlag.stepAccuracyRawCaptureUpload` switched off - simply never uploads the
    /// buffer, which is the entirety of "discard" here: nothing was ever persisted to begin with.
    private func uploadRawCaptureIfWarranted(
        workout: Workout,
        metadata: HeadphoneMotionWorkoutMetadata,
        appSteps: Int,
        machineReportedSteps: Int,
        discrepancyAbs: Int
    ) {
        guard StepAccuracyRawCaptureRetentionPolicy.shouldRetain(
            machineReportedSteps: machineReportedSteps,
            discrepancyAbs: discrepancyAbs,
            wasHeadphoneConnectedThroughoutClimb: metadata.wasHeadphoneConnectedThroughoutClimb
        ), let recordedResult, let rawCapture = recordedResult.rawCapture,
           let userId = workout.ownerUserId ?? currentUserId(),
           RemoteFeatureGate.allows(
               .stepAccuracyRawCaptureUpload,
               path: "LiveClimbSessionViewModel.uploadRawCaptureIfWarranted",
               store: featureFlags
           ) else {
            return
        }

        let blob = StepAccuracyRawCaptureBlob(
            workoutId: WorkoutDocumentID.canonicalString(for: workout.id),
            metadata: metadata,
            appSteps: appSteps,
            machineReportedSteps: machineReportedSteps,
            stepDiscrepancyAbs: discrepancyAbs,
            stepCorrections: recordedResult.stepCorrections,
            rawCapture: rawCapture
        )
        let sessionID = liveActivitySessionID
        let repository = rawCaptureRepository
        let workoutId = workout.id
        let sampleCount = rawCapture.samples.count

        rawCaptureUploadTask = Task {
            defer { self.rawCaptureUploadTask = nil }
            do {
                try await repository.uploadRawCapture(userId: userId, workoutId: workoutId, blob: blob)
                AppDiagnosticsRecorder.shared.record(
                    "step_accuracy_raw_capture_uploaded",
                    details: [
                        "session_id": sessionID,
                        "sample_count": String(sampleCount),
                        "discrepancy_abs": String(discrepancyAbs)
                    ]
                )
            } catch {
                AppDiagnosticsRecorder.shared.record(
                    "step_accuracy_raw_capture_upload_failed",
                    level: .error,
                    details: [
                        "session_id": sessionID,
                        "error": error.localizedDescription
                    ]
                )
            }
        }
    }

    /// Skipping calibration also means the climb's buffered raw motion capture is discarded: the
    /// upload trigger in `uploadRawCaptureIfWarranted` requires an entered machine count, which
    /// this path never produces.
    func skipStepAccuracyCalibration() {
        TelemetryManager.shared.track(WorkoutStepAccuracyAnalyticsEvent.calibrationSkipped)
    }

    func recordLiveSplitSample() {
        guard phase == .recording,
              motionSession.status.isRecording else { return }

        _ = stepTimelineRecorder.record(
            elapsedSeconds: Int(motionSession.duration.rounded(.down)),
            cumulativeSteps: motionSession.stepCount,
            source: .headphoneMotion
        )
        paceWindow.record(elapsedSeconds: motionSession.duration, steps: totalRecordedSteps)
        recordHeartRateSampleForSessionTick()
    }

    /// The view's one-second tick. Records the split sample and lets the checkpointer write it on
    /// its own cadence; the checkpointer's timer does the same with no view mounted, so this is a
    /// second trigger, never the only one.
    func recordLiveSplitSampleAndCheckpoint() {
        recordLiveSplitSample()
        guard isActivelyRecording else { return }
        checkpointer.checkpoint(makeCheckpointSnapshot())
    }

    // MARK: - Heart rate

    var liveHeartRateStatus: LiveHeartRateStatus? {
        guard phase == .recording else { return nil }
        return LiveHeartRateStatus.resolve(
            hasRememberedDevice: heartRateMonitor.rememberedDevice != nil,
            connectionState: heartRateMonitor.connectionState,
            freshMeasurement: heartRateRecorder.currentMeasurement,
            zoneProfile: heartRateZoneProfile
        )
    }

    var heartRateSamplesSnapshot: [HeartRateDataPoint] {
        heartRateRecorder.samples
    }

    /// Buffers one reading per second-tick while recording so completed
    /// workouts carry the same heart-rate series shape enrichment writes -
    /// the existing sync pipeline uploads it with zero extra plumbing.
    func recordHeartRateSampleForSessionTick(at now: Date = Date()) {
        guard let measurement = heartRateRecorder.currentMeasurement else { return }
        recordHeartRateSample(measurement, capturedAt: now)
    }

    /// Places the reading on the logical workout timeline - the draft's start
    /// plus the resume-inclusive elapsed clock - so a resumed session extends
    /// one continuous series. Without a draft there is no timeline to anchor
    /// to, so the reading falls back to wall clock rather than being projected
    /// to a timestamp minutes in the future.
    func recordHeartRateSample(_ measurement: HeartRateMeasurement, capturedAt: Date = Date()) {
        heartRateRecorder.record(
            measurement,
            capturedAt: capturedAt,
            sessionStartedAt: activeDraft?.startedAt,
            sessionElapsed: displayedDuration
        )
    }

    var heartRateWorkoutSummary: LiveHeartRateWorkoutSummary {
        heartRateRecorder.workoutSummary
    }

    func checkpointForLifecycleChange() {
        guard phase == .recording,
              motionSession.status.isRecording else { return }

        let curve = stepTimelineRecorder.record(
            elapsedSeconds: Int(motionSession.duration.rounded(.down)),
            cumulativeSteps: motionSession.stepCount,
            source: .headphoneMotion
        )
        recordHeartRateSampleForSessionTick()
        checkpointer.checkpointForLifecycleChange(
            makeCheckpointSnapshot(splitCurve: curve),
            kind: mode.draftKind.rawValue
        )
    }

    // MARK: - Resume after a process death

    /// Settles the notice a resumed session opened with. A machine count that differs from what
    /// the sensor holds is applied as a step correction against the gap; `save` then ends the
    /// session exactly as End attempt would, so the climber who already finished on the machine
    /// gets their summary in one tap.
    func settleResumeNotice(
        machineSteps: Int?,
        save: Bool,
        modelContext: ModelContext
    ) async {
        guard let notice = resumeNotice else { return }
        resumeNotice = nil

        var source = HeadphoneSessionResumeNotice.GapSource.wallClock
        var deltaSteps = 0
        let correctedSteps = machineSteps.map {
            notice.correctedSteps(enteredSteps: $0, sensorStepsNow: motionSession.stepCount)
        }
        if let machineSteps, let correctedSteps, correctedSteps != motionSession.stepCount,
           let correction = motionSession.applyStepCorrection(
               correctedSteps: correctedSteps,
               trackingGapDuration: notice.gap
           ) {
            _ = stepTimelineRecorder.recordCorrection(correction)
            paceWindow.reset()
            deltaSteps = correction.deltaSteps
            source = machineSteps == notice.suggestedSteps && notice.phoneEstimateSteps ?? 0 > 0
                ? .pedometer
                : .machine
            checkpointer.checkpoint(makeCheckpointSnapshot(), force: true)
        }

        TelemetryManager.shared.track(
            HeadphoneSessionRecoveryAnalyticsEvent.sessionResumed(
                mode: mode.draftKind,
                gapSeconds: Int(notice.gap.rounded(.down)),
                gapCreditedSeconds: Int(notice.creditedGap.rounded(.down)),
                lossReason: notice.lossReason,
                source: source,
                deltaSteps: deltaSteps,
                action: save ? .save : .keepCounting
            )
        )

        if save {
            await finishAndSave(modelContext: modelContext, reason: .userStopped)
        } else {
            Task { [weak self] in
                await self?.refreshReplayLeaderboardIfNeeded(force: true)
                await self?.updateLiveActivity(force: true)
            }
        }
    }

    /// The phone's own count across the gap arrived after the session started; offer it.
    func attachPhoneStepEstimate(_ steps: Int) {
        guard var notice = resumeNotice else { return }
        notice.phoneEstimateSteps = steps
        resumeNotice = notice
    }

    private func recordLiveStepSample(_ sample: LiveClimbStepSample) {
        guard phase == .recording,
              motionSession.status.isRecording else { return }

        _ = stepTimelineRecorder.record(sample)
        paceWindow.record(elapsedSeconds: motionSession.duration, steps: totalRecordedSteps)
        Task { [weak self] in
            await self?.updateLiveActivity()
        }
    }

    func refreshReplayLeaderboardIfNeeded(force: Bool = false) async {
        guard phase == .recording else { return }

        let requestedAt = now()

        startLeaderboardSummaryFetchIfNeeded(force: force, now: requestedAt)

        guard !isLeaderboardRefreshInFlight else { return }

        let forceFreshWindow = force ||
            shouldForceFreshLeaderboardWindowRefresh(now: requestedAt) ||
            shouldForcePeriodicLeaderboardWindowRefresh(now: requestedAt)

        isLeaderboardRefreshInFlight = true
        defer { isLeaderboardRefreshInFlight = false }

        recordLiveSplitSample()

        if !hasBegunLeaderboardSession {
            await leaderboardService.beginLiveSession()
            hasBegunLeaderboardSession = true
        }

        do {
#if DEBUG
            let refreshStartedAt = Date()
#endif
            if let window = try await leaderboardService.refreshIfNeeded(
                context: replayContext,
                elapsedSeconds: Int(displayedDuration.rounded(.down)),
                currentSteps: totalRecordedSteps,
                force: forceFreshWindow
            ) {
                leaderboardWindow = window
#if DEBUG
                let duration = Date().timeIntervalSince(refreshStartedAt)
                debugLog(
                    "Live replay leaderboard fetched \(replayContext.contextKey) " +
                    "bucket=\(window.bucketIndex) rank=\(window.currentUserRank ?? -1) " +
                    "rows=\(window.rows.count) force=\(forceFreshWindow) " +
                    "steps=\(totalRecordedSteps) duration=\(String(format: "%.2f", duration))s"
                )
#endif
            } else {
#if DEBUG
                debugLog(
                    "Live replay leaderboard skipped \(replayContext.contextKey) " +
                    "force=\(forceFreshWindow) steps=\(totalRecordedSteps)"
                )
#endif
            }

            leaderboardFetchFailed = false
        } catch {
#if DEBUG
            debugLog("Live replay leaderboard fetch failed for \(replayContext.contextKey): \(error.localizedDescription)")
#endif
            leaderboardFetchFailed = true
        }

        await updateLiveActivity(force: force || forceFreshWindow)
    }

    func updateLiveActivity(force: Bool = false) async {
        await updateLiveActivity(status: nil, force: force)
    }

    private func makeDraft() -> ActiveHeadphoneWorkoutDraft {
        ActiveHeadphoneWorkoutDraft(
            sessionID: liveActivitySessionID,
            kind: mode.draftKind,
            startedAt: now(),
            title: mode.title,
            subtitle: mode.subtitle,
            workoutName: mode.workoutName,
            targetStepCount: mode.targetStepCount,
            targetDurationSeconds: mode.targetDuration,
            climbId: mode.climb?.id,
            justClimbGoalKind: mode.justClimbGoal?.kind,
            justClimbDurationMinutes: mode.justClimbGoal?.durationMinutes,
            justClimbStepCount: mode.justClimbGoal?.stepCount
        )
    }

    private func makeCheckpointSnapshot(
        result: HeadphoneMotionSessionResult? = nil,
        splitCurve: LiveReplaySplitCurve? = nil
    ) -> HeadphoneSessionCheckpointSnapshot {
        HeadphoneSessionCheckpointSnapshot(
            steps: result?.steps ?? totalRecordedSteps,
            durationSeconds: result?.duration ?? displayedDuration,
            sampleCount: result?.sampleCount ?? motionSession.sampleCount,
            splitCurve: splitCurve ?? stepTimelineRecorder.curve,
            trackingIntegrity: result?.trackingIntegrity ?? motionSession.trackingIntegrity,
            stepCorrections: result?.stepCorrections ?? motionSession.stepCorrectionsSnapshot,
            heartRateBuffer: heartRateRecorder.sampleBuffer,
            motionStatus: String(describing: motionSession.status)
        )
    }

    /// Starts the read behind the field-size count, and never waits on it.
    ///
    /// The race rows are what a climber is here for and the count is garnish, so the
    /// count runs in its own task, off the window path's in-flight slot, with its own
    /// error handling: no latency and no failure of this read can reach
    /// `leaderboardWindow`, `leaderboardRows` or `leaderboardFetchFailed`. A blip on
    /// the session's one forced fetch used to silence the line for the whole race, so
    /// an unanswered count keeps asking - paced by the clock, and only until the
    /// server answers once.
    private func startLeaderboardSummaryFetchIfNeeded(force: Bool, now: Date) {
        guard leaderboardSummaryFetchTask == nil,
              force || shouldRetryLeaderboardSummary(now: now) else {
            return
        }

        leaderboardSummaryFetchTask = Task { [weak self] in
            await self?.fetchLeaderboardSummary()
        }
    }

    private func fetchLeaderboardSummary() async {
        defer { leaderboardSummaryFetchTask = nil }

        do {
            leaderboardSummary = try await leaderboardService.fetchSummary(context: replayContext)
            hasFetchedLeaderboardSummary = true
            nextLeaderboardSummaryAttemptAt = nil
        } catch {
#if DEBUG
            debugLog(
                "Live replay leaderboard summary unavailable for \(replayContext.contextKey): " +
                "\(error.localizedDescription)"
            )
#endif
            nextLeaderboardSummaryAttemptAt = now().addingTimeInterval(leaderboardSummaryRetryInterval)
        }
    }

    private func shouldRetryLeaderboardSummary(now: Date) -> Bool {
        guard !hasFetchedLeaderboardSummary else { return false }
        guard let nextLeaderboardSummaryAttemptAt else { return true }

        return now >= nextLeaderboardSummaryAttemptAt
    }

    private func shouldForceFreshLeaderboardWindowRefresh(now: Date) -> Bool {
        guard let leaderboardWindow,
              leaderboardWindow.needsFreshWindow(
                currentSteps: totalRecordedSteps,
                currentElapsedSeconds: Int(displayedDuration.rounded(.down))
              ) else {
            return false
        }

        if let lastExhaustedLeaderboardWindowRefreshAt,
           now.timeIntervalSince(lastExhaustedLeaderboardWindowRefreshAt) < 2 {
            return false
        }

        lastExhaustedLeaderboardWindowRefreshAt = now
        return true
    }

    private func shouldForcePeriodicLeaderboardWindowRefresh(now: Date) -> Bool {
        guard leaderboardWindow != nil else { return false }

        if let lastPeriodicLeaderboardWindowRefreshAt,
           now.timeIntervalSince(lastPeriodicLeaderboardWindowRefreshAt) < 5 {
            return false
        }

        lastPeriodicLeaderboardWindowRefreshAt = now
        return true
    }

    private func beginLiveActivity() async {
        await liveActivityManager.start(
            climb: mode.climb,
            sessionID: liveActivitySessionID,
            sessionTitle: mode.title,
            sessionSubtitle: mode.subtitle,
            targetSteps: mode.targetStepCount ?? 0,
            steps: totalRecordedSteps,
            rank: currentLeaderboardRank,
            rankTotal: leaderboardTotalClimbers,
            standing: leaderboardStanding,
            duration: displayedDuration,
            progress: liveActivityProgress
        )
    }

    private func updateLiveActivity(
        status: LiveClimbActivityStatus?,
        force: Bool = false
    ) async {
        guard phase == .recording || phase == .saving else { return }

        await liveActivityManager.update(
            steps: totalRecordedSteps,
            rank: currentLeaderboardRank,
            rankTotal: leaderboardTotalClimbers,
            standing: leaderboardStanding,
            duration: displayedDuration,
            progress: liveActivityProgress,
            status: status,
            force: force
        )
    }

    private var liveActivityProgress: Double {
        totalProgressFraction
    }

    private struct SavedLiveClimbSession {
        let workout: Workout
        let attemptStatus: ClimbAttemptStatus
    }

    private func saveWorkout(
        from result: HeadphoneMotionSessionResult,
        splitCurve: LiveReplaySplitCurve,
        modelContext: ModelContext
    ) throws -> SavedLiveClimbSession {
        var attempt: ClimbAttempt?
        if let climb = mode.climb {
            attempt = try climbService.prepareLiveClimbAttempt(
                for: climb,
                startedAt: result.startedAt,
                modelContext: modelContext
            )
        }

        let floors = Workout.stepsToFloors(result.steps)
        let headphoneRouteAtSave = HeadphoneAudioRouteInspector.currentSnapshot()
        var motionDiagnostics = result.diagnostics
        motionDiagnostics?.presenceProbe = presenceProbe
        motionDiagnostics?.presenceGateMode = presenceGateMode
        let isMotionCapableHeadphoneConnectedAtStart = motionDiagnostics?.wasReceivingMotionAtStart
        let isMotionCapableHeadphoneConnectedAtSave = motionDiagnostics?.wasReceivingMotionAtStop
        let didHeadphoneMotionDataFlow = result.sampleCount > 0
        let metadata = HeadphoneMotionWorkoutMetadata(
            sampleCount: result.sampleCount,
            trackingMode: mode.trackingMode,
            climbId: mode.climb?.id,
            targetStepCount: targetRemainingSteps,
            climbTargetStepCount: mode.climb?.referenceStepCount,
            targetDurationSeconds: mode.targetDuration,
            stopReason: result.stopReason,
            splitCurve: splitCurve,
            trackingIntegrity: result.trackingIntegrity,
            stepCorrections: result.stepCorrections,
            heartRateCoverage: HeartRateTraceCoverage(
                samples: heartRateRecorder.samples,
                sessionStartedAt: result.startedAt,
                sessionDuration: result.duration
            ),
            headphoneRouteAtStart: headphoneRouteAtStart,
            headphoneRouteAtSave: headphoneRouteAtSave,
            isMotionCapableHeadphoneConnectedAtStart: isMotionCapableHeadphoneConnectedAtStart,
            isMotionCapableHeadphoneConnectedAtSave: isMotionCapableHeadphoneConnectedAtSave,
            didHeadphoneMotionDataFlow: didHeadphoneMotionDataFlow,
            motionDiagnostics: motionDiagnostics
        )

        let heartRateSummary = heartRateWorkoutSummary

        let workout = Workout(
            name: mode.workoutName,
            date: result.startedAt,
            duration: max(result.duration, 1),
            steps: result.steps,
            floors: floors,
            stepsPerFloor: Workout.defaultStepsPerFloor,
            avgHeartRate: heartRateSummary.averageHeartRate,
            maxHeartRate: heartRateSummary.maximumHeartRate,
            heartRateTimeSeries: heartRateSummary.timeSeries,
            source: .headphoneMotion,
            deviceModel: UIDevice.current.model,
            sourceMetadata: metadata.jsonString
        )

        modelContext.insert(workout)
        try modelContext.save()

        var settledAttempt: ClimbAttempt?
        if mode.isLandmarkClimb {
            settledAttempt = try climbService.apply(workouts: [workout], modelContext: modelContext)
        }

        try WorkoutMutationHandler.shared.workoutsDidChange(
            modelContext: modelContext,
            mutation: .created([LeaderboardWorkoutSnapshot(workout: workout)]),
            newWorkouts: [workout],
            changedWorkouts: [workout]
        )
        AppleHealthEnrichmentService.shared.trackNewlyRecordedWorkout(
            workout,
            modelContext: modelContext
        )

        TelemetryManager.shared.track(
            WorkoutStepAccuracyAnalyticsEvent.recorded(
                headphoneFamilyAtStart: headphoneRouteAtStart?.family ?? .none,
                isHeadphoneClassOutputConnectedAtStart: headphoneRouteAtStart?.isHeadphoneClassOutputConnected ?? false,
                isMotionCapableHeadphoneConnectedAtStart: isMotionCapableHeadphoneConnectedAtStart ?? false,
                headphoneFamilyAtSave: headphoneRouteAtSave.family,
                isHeadphoneClassOutputConnectedAtSave: headphoneRouteAtSave.isHeadphoneClassOutputConnected,
                isMotionCapableHeadphoneConnectedAtSave: isMotionCapableHeadphoneConnectedAtSave ?? false,
                didHeadphoneChangeDuringClimb: metadata.didHeadphoneChangeDuringClimb ?? false,
                didHeadphoneMotionDataFlow: didHeadphoneMotionDataFlow,
                steps: result.steps,
                trackingMode: mode.trackingMode
            )
        )

        // Just Climb sessions have no attempt to rank - saving one is the finish.
        return SavedLiveClimbSession(
            workout: workout,
            attemptStatus: settledAttempt?.status ?? attempt?.status ?? .completed
        )
    }

    private func trackSavedAttempt(
        result: HeadphoneMotionSessionResult,
        status: ClimbAttemptStatus
    ) {
        let durationSeconds = Int(result.duration.rounded(.down))

        if case .justClimb(let goal) = mode {
            TelemetryManager.shared.track(
                WorkoutSessionAnalyticsEvent.justClimbSaved(
                    context: JustClimbAnalyticsContext(
                        goal: goal,
                        entryPoint: analyticsEntryPoint
                    ),
                    durationSeconds: durationSeconds,
                    steps: result.steps,
                    progressFraction: totalProgressFraction,
                    stopReason: result.stopReason.rawValue,
                    correctionCount: result.stepCorrections.count,
                    trackingUnavailableSeconds: Int(result.trackingIntegrity.totalUnavailableDuration.rounded(.down))
                )
            )
            return
        }

        guard let climb = mode.climb else { return }

        switch status {
        case .completed:
            TelemetryManager.shared.track(
                LiveClimbAnalyticsEvent.attemptCompleted(
                    climb: climb,
                    entryPoint: analyticsEntryPoint,
                    durationSeconds: durationSeconds,
                    steps: result.steps,
                    rank: completionLeaderboardRank,
                    rankTotal: completionLeaderboardTotal
                )
            )
        case .active, .failed, .abandoned:
            TelemetryManager.shared.track(
                LiveClimbAnalyticsEvent.attemptSaved(
                    climb: climb,
                    entryPoint: analyticsEntryPoint,
                    outcome: LiveClimbAnalyticsEvent.AttemptOutcome(status: status),
                    durationSeconds: durationSeconds,
                    steps: result.steps,
                    progressFraction: totalProgressFraction
                )
            )
        }
    }
}

/// A session is one object for as long as it runs, so a presenter pushes the session itself:
/// Home hands `navigationDestination(item:)` the session a START tap began, and the screen is
/// built from that item alone.
extension LiveClimbSessionViewModel: Hashable {
    nonisolated static func == (lhs: LiveClimbSessionViewModel, rhs: LiveClimbSessionViewModel) -> Bool {
        lhs === rhs
    }

    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}
