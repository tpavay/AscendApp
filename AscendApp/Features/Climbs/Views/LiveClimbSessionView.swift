@preconcurrency import FirebaseAuth
import SwiftData
import SwiftUI

struct LiveClimbSessionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(ModerationStore.self) private var moderationStore

    @State private var viewModel: LiveClimbSessionViewModel
    @State private var showingZeroStepEndOptions = false
    @State private var showingProgressEndOptions = false
    @State private var countdownValue = 3
    @State private var hasStartedRecording = false
    @State private var countdownRunID = 0
    @State private var showingHeadphoneRequirement = false
    @State private var showingHeadphoneWarning = false
    /// Set by Start Anyway on the warning, so the countdown it re-runs does not check again.
    @State private var startsWithoutHeadphoneMotion = false
    @State private var showingMotionAccessRequirement = false
    @State private var didTrackMotionAccessRequirement = false
    @State private var motionAccessGate = HeadphoneMotionAccessGate()
    @State private var presenceProbe = HeadphoneMotionPresenceProbe()
    @State private var showingCompatibleHeadphones = false
    @State private var didTrackHeadphoneRequirement = false
    @State private var stepSyncValue = ""
    @State private var selectedTab: LiveClimbSessionTab = .justMe
    @State private var liveActivityControlRegistrationID = UUID().uuidString
    @State private var screenPresenceToken = UUID()
    @State private var showingRatingEnjoymentPrompt = false
    /// Latched for the rest of this screen's life once the summary hands off to the sentiment
    /// question. The alert's own binding cannot stand in for it: SwiftUI clears that binding as
    /// the answer is tapped, which would remount the summary - and re-fire its `summaryViewed`
    /// telemetry - underneath the pop animation.
    @State private var didHandOffToRatingPrompt = false
    @State private var showingStepAccuracyCalibration = false
    /// Same latch as `didHandOffToRatingPrompt`, for the same reason: once the summary hands off
    /// to the calibration sheet, the summary must not remount underneath it.
    @State private var didHandOffToStepAccuracyCalibration = false
    @State private var didSubmitStepAccuracyCalibration = false
    /// Ascend Mountain's developer read-out; only a Dev build running Mountain creates one.
    @State private var mountainDebugState: MountainDebugState?
    /// Who races on the Mountain, and the ghosts that puts on the stairs.
    @State private var mountainRace: AscendMountainRace
    /// Where on the Mountain this climb begins: the climber's steps across every climb before it.
    @State private var mountainJourney = MountainJourney()
    @State private var showingMountainRaceSheet = false
    /// The climber's own athlete on the Mountain.
    private let athleteLookStore = AthleteLookStore.shared

    /// Where Ascend Mountain reads the climbers someone can filter the race to.
    private let mountainBoard: MountainRaceBoard
    /// How hard a probe that saw no headphone motion stops the start, read fresh at every start.
    private let presenceGateMode: () -> HeadphonePresenceGateMode
    private let liveTick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    /// How this session is drawn, read off the session the screen holds on every pass and never
    /// kept as a value of this struct. SwiftUI rebuilds the struct whenever the presenting view
    /// updates, while `@State` keeps the session it was first handed, so a stored copy can drift
    /// from that session: the screen drew the Mountain over a session that said Classic, and the
    /// Live Activity then reopened that session as the Just Me page mid-climb.
    private var experience: JustClimbExperience {
        viewModel.experience
    }

    init(
        climb: Climb,
        analyticsEntryPoint: LiveClimbAnalyticsEvent.EntryPoint = .unknown
    ) {
        _viewModel = State(initialValue: LiveClimbSessionViewModel(
            climb: climb,
            analyticsEntryPoint: analyticsEntryPoint
        ))
        _mountainRace = State(initialValue: AscendMountainRace())
        mountainBoard = FirestoreLiveReplayLeaderboardRepository.shared
        presenceGateMode = { HeadphonePresenceGateMode.current() }
    }

    init(
        viewModel: LiveClimbSessionViewModel,
        mountainBoard: MountainRaceBoard = FirestoreLiveReplayLeaderboardRepository.shared,
        mountainFilterStore: MountainRaceFilterRepository = FirestoreMountainRaceFilterRepository.shared,
        athleteLooks: AthleteLookRepository = FirestoreAthleteLookRepository.shared,
        motionAccessGate: HeadphoneMotionAccessGate = HeadphoneMotionAccessGate(),
        presenceProbe: HeadphoneMotionPresenceProbe = HeadphoneMotionPresenceProbe(),
        presenceGateMode: @escaping () -> HeadphonePresenceGateMode = { HeadphonePresenceGateMode.current() }
    ) {
        _viewModel = State(initialValue: viewModel)
        _motionAccessGate = State(initialValue: motionAccessGate)
        _presenceProbe = State(initialValue: presenceProbe)
        self.presenceGateMode = presenceGateMode
        // A session reopened mid-climb is already recording, so its first frame is the climb
        // rather than the pre-start chrome animating away.
        _hasStartedRecording = State(initialValue: viewModel.phase != .idle)
        self.mountainBoard = mountainBoard
        let isMountain = viewModel.experience == .mountain
        _mountainRace = State(initialValue: isMountain
            ? AscendMountainRace(
                goal: viewModel.mode.justClimbGoal,
                board: mountainBoard,
                filterStore: mountainFilterStore,
                looks: athleteLooks,
                userId: Auth.auth().currentUser?.uid
            )
            : AscendMountainRace())
#if DEBUG
        if isMountain {
            _mountainDebugState = State(initialValue: MountainDebugState())
        }
#endif
    }

    var body: some View {
        ZStack {
            sessionBackground

            if didHandOffToRatingPrompt || didHandOffToStepAccuracyCalibration {
                EmptyView()
            } else if let savedWorkout = viewModel.savedWorkout {
                // A saved attempt always earns the same completion summary, ranked or not - an
                // incomplete climb still gets its splits, it just carries no rank, matching how
                // the share card already treats an attempt the server never published to the
                // replay index (`SavedClimbShareStanding`).
                LiveClimbCompletionSummaryView(
                    climb: viewModel.mode.climb,
                    workout: savedWorkout,
                    leaderboardRank: viewModel.shouldShowRankedCompletionSummary
                        ? viewModel.completionLeaderboardRank : nil,
                    leaderboardTotal: viewModel.shouldShowRankedCompletionSummary
                        ? viewModel.completionLeaderboardTotal : nil,
                    leaderboardRankBasis: .liveSession,
                    leaderboardContext: viewModel.replayContext,
                    ranksOnLeaderboard: viewModel.shouldShowRankedCompletionSummary,
                    achievementTitleOverride: viewModel.shouldShowRankedCompletionSummary
                        ? nil : "PROGRESS SAVED",
                    onDone: handleCompletionSummaryDismissed
                )
            } else {
                sessionContent

                if !hasStartedRecording && viewModel.phase == .idle {
                    LiveSessionCountdownOverlay(value: countdownValue)
                }

                if showingHeadphoneRequirement {
                    headphoneRequiredOverlay
                }

                if showingHeadphoneWarning {
                    headphoneWarningOverlay
                }

                if showingMotionAccessRequirement {
                    motionAccessRequiredOverlay
                }

                if let stepSyncPrompt = viewModel.stepSyncPrompt {
                    stepSyncOverlay(prompt: stepSyncPrompt)
                }

                if showingZeroStepEndOptions || showingProgressEndOptions {
                    endAttemptOverlay
                }
            }
        }
        .preferredColorScheme(.dark)
        .keepsScreenAwake(shouldKeepScreenAwake, reason: "Live climb tracking")
        .navigationBarBackButtonHidden(true)
        .sheet(isPresented: $showingCompatibleHeadphones) {
            CompatibleHeadphonesHelpSheet()
                .appSheetStyle(.fitted())
        }
        .sheet(isPresented: $showingMountainRaceSheet) {
            AscendMountainRaceSheet(race: mountainRace, isAloneOnBoard: !viewModel.leaderboardStanding.showsLeaderboardRank) {
                AscendMountainFilterSheet(
                    board: mountainBoard,
                    context: viewModel.replayContext,
                    chosen: mountainRace.selection.chosen,
                    nearSteps: mountainFilterNearSteps,
                    onDone: { mountainRace.choose($0) }
                )
                .appSheetStyle(.large)
            }
            .appSheetStyle(.fitted())
        }
        .task {
            guard experience == .mountain else { return }
            async let chosen: Void = mountainRace.loadChosen()
            if let userId = Auth.auth().currentUser?.uid {
                await athleteLookStore.load(userId: userId)
            }
            await chosen
        }
        .task {
            guard experience == .mountain else { return }
            await mountainJourney.load(userId: Auth.auth().currentUser?.uid)
        }
        .onChange(of: viewModel.leaderboardWindow) { _, window in
            guard experience == .mountain, let window else { return }
            mountainRace.ingest(window, identities: moderationStore.moderate(window.rows), now: viewModel.displayedDuration)
            Task { await mountainRace.refreshLooks() }
        }
        .sheet(
            isPresented: $showingStepAccuracyCalibration,
            onDismiss: handleStepAccuracyCalibrationDismissed
        ) {
            StepAccuracyCalibrationPromptView(
                appSteps: viewModel.savedWorkout?.steps ?? 0,
                onSubmit: { machineSteps in
                    didSubmitStepAccuracyCalibration = true
                    viewModel.submitStepAccuracyCalibration(
                        machineReportedSteps: machineSteps,
                        modelContext: modelContext
                    )
                    showingStepAccuracyCalibration = false
                },
                onSkip: {
                    showingStepAccuracyCalibration = false
                }
            )
            .appSheetStyle(.fitted())
        }
        .alert("Enjoying Ascend?", isPresented: $showingRatingEnjoymentPrompt) {
            Button("Yes") {
                handleRatingEnjoymentResponse(.yes)
            }

            Button("No", role: .cancel) {
                handleRatingEnjoymentResponse(.no)
            }
        } message: {
            Text("If Ascend made this climb better, leave a quick rating.")
        }
        .onChange(of: showingRatingEnjoymentPrompt) { _, isPresenting in
            // The alert closing is the only way off this screen once the summary has handed off,
            // whether the climber answered or the system took the alert away.
            guard didHandOffToRatingPrompt, !isPresenting else { return }
            dismiss()
        }
        .onAppear {
            motionAccessGate.isAppActive = scenePhase == .active
            registerLiveActivityControls()
            HeadphoneSessionScreenPresence.shared.didAppear(
                sessionID: viewModel.liveActivitySessionID,
                token: screenPresenceToken
            )
        }
        .onDisappear {
            LiveClimbActivityCommandCenter.shared.unregister(
                sessionID: viewModel.liveActivitySessionID,
                registrationID: liveActivityControlRegistrationID
            )
            HeadphoneSessionScreenPresence.shared.didDisappear(
                sessionID: viewModel.liveActivitySessionID,
                token: screenPresenceToken
            )
            viewModel.cancelPreparedBackgroundSession()
        }
        .sheet(
            item: Binding(
                get: { viewModel.phase == .recording ? viewModel.resumeNotice : nil },
                set: { _ in }
            )
        ) { notice in
            HeadphoneSessionResumeSheet(
                notice: notice,
                sessionLabel: viewModel.mode.isLandmarkClimb ? "climb" : "session",
                onSave: { machineSteps in
                    Task {
                        await viewModel.settleResumeNotice(
                            machineSteps: machineSteps,
                            save: true,
                            modelContext: modelContext
                        )
                    }
                },
                onKeepCounting: { machineSteps in
                    Task {
                        await viewModel.settleResumeNotice(
                            machineSteps: machineSteps,
                            save: false,
                            modelContext: modelContext
                        )
                    }
                }
            )
            .appSheetStyle(.fitted(), isInteractiveDismissDisabled: true)
        }
        .task(id: countdownRunID) {
            await runCountdownThenStart()
        }
        .task {
            // The cut-out comes from the climb-image cache (prefetched from Climb Detail) or is
            // fetched now; the photo layout holds the tab until it lands, however long that takes.
            await viewModel.loadProgressArtworkIfNeeded()
        }
        .task(id: viewModel.stepSyncConfirmation?.id) {
            guard viewModel.stepSyncConfirmation != nil else { return }

            do {
                try await Task.sleep(for: .seconds(3))
            } catch {
                return
            }

            viewModel.dismissStepSyncConfirmation()
        }
        .onChange(of: viewModel.stepSyncPrompt?.id) { _, _ in
            stepSyncValue = viewModel.stepSyncPrompt.map { String($0.detectedSteps) } ?? ""
        }
        .onChange(of: stepSyncValue) { _, newValue in
            let filteredValue = newValue.filter(\.isNumber)
            if filteredValue != newValue {
                stepSyncValue = filteredValue
            }
        }
        .onChange(of: viewModel.motionSession.targetReached) { _, reached in
            guard reached, hasStartedRecording else { return }
            Task {
                await finishIfStepsRecorded(reason: .targetReached)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            motionAccessGate.isAppActive = phase == .active
            if phase == .active {
                retryAfterMotionAccessChangeIfNeeded()
            }
            guard phase == .inactive || phase == .background else { return }
            viewModel.checkpointForLifecycleChange()
        }
        .onReceive(liveTick) { _ in
            guard hasStartedRecording, viewModel.isActivelyRecording else { return }
            viewModel.recordLiveSplitSampleAndCheckpoint()
            viewModel.evaluateStepSyncPrompt()
            if viewModel.durationGoalReached {
                Task {
                    await finishIfStepsRecorded(reason: .targetReached)
                }
                return
            }
            Task {
                await viewModel.refreshReplayLeaderboardIfNeeded()
                if experience == .mountain {
                    let context = viewModel.replayContext
                    await mountainRace.refreshChosen(
                        context: context,
                        bucketIndex: Int(viewModel.displayedDuration) / context.bucketIntervalSeconds,
                        now: viewModel.displayedDuration,
                        moderate: { moderationStore.moderate($0) }
                    )
                    await mountainRace.refreshLooks()
                }
            }
        }
        .trackOnce(screen: .liveClimbSession)
    }

    private func handleCompletionSummaryDismissed(
        _ surface: LiveClimbAnalyticsEvent.SummaryDismissSurface
    ) {
        guard case .doneButton = surface else {
            dismiss()
            return
        }

        // The result screen has already been dismissed at this point, so both the calibration
        // prompt and the sentiment question below land after the celebration rather than
        // covering the rank and stats the climber just earned.
        guard viewModel.shouldOfferStepAccuracyCalibration else {
            presentRatingPromptOrDismiss()
            return
        }

        didHandOffToStepAccuracyCalibration = true
        showingStepAccuracyCalibration = true
    }

    /// Runs once the sheet has finished leaving the screen, however it left - Submit, Skip, or a
    /// swipe down - so the rating alert is never raised against a sheet still animating out.
    private func handleStepAccuracyCalibrationDismissed() {
        guard didHandOffToStepAccuracyCalibration else { return }
        if !didSubmitStepAccuracyCalibration {
            viewModel.skipStepAccuracyCalibration()
        }
        presentRatingPromptOrDismiss()
    }

    private func presentRatingPromptOrDismiss() {
        guard viewModel.mode.climb != nil,
              AppStoreRatingManager.shared.shouldAskEnjoymentQuestionAfterFirstLiveClimb(
                  completedLiveClimbCount: completedLiveClimbCount
              ) else {
            dismiss()
            return
        }

        didHandOffToRatingPrompt = true
        showingRatingEnjoymentPrompt = true
    }

    private func handleRatingEnjoymentResponse(_ response: AppStoreRatingManager.EnjoymentResponse) {
        AppStoreRatingManager.shared.recordEnjoymentResponse(response)

        guard response == .yes else { return }

        AppStoreRatingManager.shared.requestReview()
    }

    private var completedLiveClimbCount: Int {
        let completedStatus = ClimbAttemptStatus.completed.rawValue
        let descriptor = FetchDescriptor<ClimbAttempt>(
            predicate: #Predicate<ClimbAttempt> { attempt in
                attempt.statusRawValue == completedStatus
            }
        )

        return (try? modelContext.fetchCount(descriptor)) ?? 0
    }

    /// A flat black backdrop everywhere except the Just Me tab on a real landmark
    /// climb, which gets the climb's own hero photo instead - full-bleed, with a
    /// bottom-anchored scrim carrying legibility for the chrome and stats drawn
    /// over it. An open Just Climb has no landmark and therefore no photo to show,
    /// and a climb with a progress cut-out keeps the black: its landmark is drawn
    /// in the tab itself, and a photo of the same landmark behind it would compete.
    private var sessionBackground: some View {
        ZStack {
            Color.black

            if showsMountain {
                mountainBackdrop
                    .overlay {
                        // The leaderboard page reads over the world, not through it.
                        Color.black
                            .opacity(viewModel.isRecording && selectedTab == .leaderboard ? 0.95 : 0)
                            .allowsHitTesting(false)
                    }
                    .animation(.easeInOut(duration: 0.25), value: selectedTab)
            } else if showsClimbPhotoBackground, let climb = viewModel.mode.climb {
                ClimbArtworkView(climb: climb, variant: .hero)
                    .overlay(
                        LinearGradient(
                            colors: [
                                .black.opacity(0.18),
                                .black.opacity(0.4),
                                .black.opacity(0.97)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.25), value: showsClimbPhotoBackground)
    }

    /// Ascend Mountain draws the world behind the countdown and the climb, and gives way to the
    /// completion summary like any other backdrop.
    private var showsMountain: Bool {
        experience == .mountain && viewModel.savedWorkout == nil
    }

    private var mountainBackdrop: some View {
        let viewModel = viewModel
        let race = mountainRace
        let looks = athleteLookStore
        let journey = mountainJourney
        return AscendMountainRealityView(
            seed: MountainCourse.ascendMountainSeed,
            stepSource: { viewModel.totalRecordedSteps },
            debugState: mountainDebugState,
            ghostSource: { race.ghosts },
            markerSource: { race.markers },
            elapsedSource: { viewModel.displayedDuration },
            athleteLook: { looks.current },
            journeySource: { journey.startSteps },
            packReport: { race.drawnPack = $0 }
        )
        .overlay {
            // Legibility for the chrome above and the stat row and controls below.
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.55), location: 0),
                    .init(color: .clear, location: 0.26),
                    .init(color: .clear, location: 0.7),
                    .init(color: .black.opacity(0.7), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
        }
    }

    /// Redundant against a full-bleed photo, so the small artwork thumbnail in
    /// the top chrome only makes sense where there is no photo behind it. Gated
    /// on the same condition `liveLeaderboardSection` uses to decide whether the
    /// redesigned Just Me content - as opposed to the idle/countdown screen or
    /// the leaderboard panel - is actually on screen.
    private var showsClimbPhotoBackground: Bool {
        showsLandmarkOnJustMe && viewModel.progressArtwork == nil
    }

    /// Whether the Just Me tab is on screen drawing this climb's landmark - as the full-bleed
    /// photo or as the progress cut-out - which is what makes the chrome thumbnail redundant.
    private var showsLandmarkOnJustMe: Bool {
        viewModel.isRecording && selectedTab == .justMe && viewModel.mode.climb != nil
    }

    private var sessionContent: some View {
        VStack(spacing: 0) {
            topChrome

            trackingStatusBanner
                .padding(.horizontal, 20)
                .padding(.top, 10)

            liveLeaderboardSection
                .frame(maxHeight: .infinity)
                .padding(.horizontal, 18)
                .padding(.top, 12)

            bottomControls
                .padding(.horizontal, 22)
                .padding(.top, 10)
                .padding(.bottom, 18)
        }
    }

    private var shouldKeepScreenAwake: Bool {
        guard !showingHeadphoneRequirement, !showingHeadphoneWarning else { return false }

        switch viewModel.phase {
        case .idle, .recording, .saving:
            return true
        case .saved, .failed:
            return false
        }
    }

    private var topChrome: some View {
        // The leading back button and artwork thumbnail collapse in place (width + opacity) rather
        // than being inserted/removed from the HStack. A conditional `if` here would change this
        // row's child count in the same instant `sessionBackground`'s photo crossfades in, forcing
        // an unanimated reflow of the title/subtitle that could paint a transitional frame mid-fade;
        // collapsing keeps every child's identity and position in this HStack stable throughout.
        HStack(spacing: 0) {
            OnboardingBackButton {
                dismiss()
            }
            .accessibilityLabel("Close")
            .frame(width: hasStartedRecording ? 0 : 44, height: hasStartedRecording ? 0 : 44)
            .opacity(hasStartedRecording ? 0 : 1)
            .allowsHitTesting(!hasStartedRecording)
            .accessibilityHidden(hasStartedRecording)
            .clipped()

            Spacer(minLength: 0)
                .frame(width: hasStartedRecording ? 0 : 10)

            sessionArtwork
                .frame(width: showsLandmarkOnJustMe ? 0 : 42, height: showsLandmarkOnJustMe ? 0 : 42)
                .opacity(showsLandmarkOnJustMe ? 0 : 1)
                .accessibilityHidden(showsLandmarkOnJustMe)
                .clipped()

            Spacer(minLength: 0)
                .frame(width: showsLandmarkOnJustMe ? 0 : 10)

            VStack(alignment: .leading, spacing: 3) {
                Text(viewModel.mode.title)
                    .font(.montserratBold(size: 15))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.55), radius: 4, y: 1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)

                Text(viewModel.mode.subtitle)
                    .font(.montserratMedium(size: 11))
                    .foregroundStyle(.white.opacity(0.56))
                    .shadow(color: .black.opacity(0.55), radius: 4, y: 1)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            // Just Me reads heart rate once, in the centered stat grid's heart-rate box
            // (`LiveClimbJustMeView.heartRateCard`) - this top-right slot is the
            // Leaderboard tab's heart-rate surface, and Just Me's on a climb with a
            // progress cut-out, whose metrics column carries no heart rate.
            if selectedTab != .justMe, let heartRateStatus = viewModel.liveHeartRateStatus {
                LiveHeartRateStatusChip(status: heartRateStatus)
                    .padding(.leading, 10)
            } else if let heartRateStatus = landmarkHeartRateStatus {
                landmarkHeartRate(status: heartRateStatus)
                    .padding(.leading, 10)
            }

            if showsMountainRacePill {
                AscendMountainRacePill(standing: viewModel.leaderboardStandingText) {
                    showingMountainRaceSheet = true
                }
                .padding(.leading, 10)
            }

            if !(viewModel.isRecording && selectedTab == .justMe) {
                Text(viewModel.elapsedClock)
                    .font(.montserratBold(size: 13))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .background(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(.white.opacity(0.10))
                    )
                    .padding(.leading, 10)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        // Recording start flips `hasStartedRecording` and `showsLandmarkOnJustMe` in the same
        // instant that `sessionBackground`'s photo/gradient crossfades in over 250ms - without a
        // matching animation here, this HStack's child count changes (back button and thumbnail
        // removed) and the title/subtitle reflow instantly, one frame ahead of the background's
        // animated transaction, which can paint a transitional layout pass mid-crossfade.
        .animation(.easeInOut(duration: 0.25), value: hasStartedRecording)
        .animation(.easeInOut(duration: 0.25), value: showsLandmarkOnJustMe)
    }

    /// Heart rate for the Just Me tab of a climb with a progress cut-out, and only while a strap
    /// is delivering a current reading - a connecting, lost or failed strap shows nothing.
    private var landmarkHeartRateStatus: LiveHeartRateStatus? {
        guard showsLandmarkOnJustMe,
              viewModel.progressArtwork != nil,
              let status = viewModel.liveHeartRateStatus,
              status.hasCurrentReading else { return nil }
        return status
    }

    private func landmarkHeartRate(status: LiveHeartRateStatus) -> some View {
        HStack(spacing: 10) {
            LiveHeartRateZoneRingBadge(status: status, diameter: 44, contentFontSize: 15)

            Text("HEART RATE")
                .font(.montserratBold(size: 10))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    @ViewBuilder
    private var sessionArtwork: some View {
        if let climb = viewModel.mode.climb {
            ClimbArtworkView(climb: climb, variant: .thumb)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.accent)
                .overlay {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.black)
                }
        }
    }

    @ViewBuilder
    private var liveLeaderboardSection: some View {
        if experience == .mountain {
            mountainSection
        } else {
            classicLiveSection
        }
    }

    /// Mountain keeps the world clear during the countdown, then swipes between its own read-out
    /// and the leaderboard once the climb is recording. The Mountain's page stands where Just Me
    /// does, so the top chrome treats the two pages exactly as it treats Classic's two tabs.
    @ViewBuilder
    private var mountainSection: some View {
        if viewModel.isRecording {
            VStack(spacing: 10) {
                TabView(selection: $selectedTab) {
                    AscendMountainSessionHUD(
                        viewModel: viewModel,
                        debugState: mountainDebugState,
                        crowd: MountainCrowdCounts(standing: viewModel.leaderboardStandingText, drawn: mountainRace.drawnPack)
                    )
                        .tag(LiveClimbSessionTab.justMe)

                    leaderboardPanel
                        .tag(LiveClimbSessionTab.leaderboard)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))

                AscendMountainPageDots(isOnLeaderboard: selectedTab == .leaderboard)
            }
        } else {
            Color.clear
        }
    }

    /// Where Filter measures "close to your best" from: the climber's best, or this climb's steps
    /// before they have one.
    private var mountainFilterNearSteps: Int {
        mountainRace.field.yourBest.map { Int($0.finalSteps.rounded()) } ?? viewModel.totalRecordedSteps
    }

    /// The race pill lives on the Mountain's own page and nowhere else.
    private var showsMountainRacePill: Bool {
        experience == .mountain && viewModel.isRecording && selectedTab == .justMe
    }

    private var classicLiveSection: some View {
        VStack(spacing: 14) {
            if viewModel.isRecording {
                LiveClimbSessionTabBar(selection: $selectedTab)
            }

            Group {
                if viewModel.isRecording && selectedTab == .justMe {
                    LiveClimbJustMeView(viewModel: viewModel)
                } else {
                    leaderboardPanel
                }
            }
            .frame(maxHeight: .infinity)
        }
        // Matches topChrome's fix: recording start swaps this Group's content (and reveals the
        // tab bar) in the same instant `sessionBackground`'s photo crossfades in - without this,
        // the swap is an instant, unanimated remount racing that 250ms animated transaction.
        .animation(.easeInOut(duration: 0.25), value: viewModel.isRecording)
        // A cut-out that arrives mid-climb swaps the photo layout for the landmark one on the
        // same curve the photo backdrop fades out on.
        .animation(.easeInOut(duration: 0.25), value: viewModel.progressArtwork != nil)
    }

    private var leaderboardPanel: some View {
        LiveReplayLeaderboardPanel(
            rows: moderationStore.moderate(viewModel.leaderboardRows),
            progressScaleSteps: viewModel.leaderboardProgressScale,
            targetStepGoal: viewModel.mode.targetStepCount,
            progress: viewModel.leaderboardCurrentProgressFraction,
            currentUserPhotoURL: currentUserPhotoURL,
            previousBestStepsAtBucket: viewModel.previousBestStepsAtBucket,
            fetchFailed: viewModel.leaderboardFetchFailed,
            standing: viewModel.leaderboardStanding,
            tint: .accent,
            effectiveColorScheme: .dark,
            showsFilter: false
        )
    }

    @ViewBuilder
    private var trackingStatusBanner: some View {
        if let confirmation = viewModel.stepSyncConfirmation {
            trackingBanner(
                iconName: "checkmark.circle.fill",
                message: "Synced with machine. Continuing from \(confirmation.correctedSteps.formatted()) steps.",
                tint: .accent
            )
        } else if viewModel.shouldShowMotionAccessStatus {
            Button(action: openAppSettings) {
                trackingBanner(
                    iconName: "figure.stair.stepper",
                    message: "Motion & Fitness is off. Turn it on in Settings to keep counting steps.",
                    tint: .accent
                )
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens Settings")
        } else if viewModel.shouldShowTrackingRecoveryStatus {
            trackingBanner(
                iconName: "airpodspro",
                message: "Headphone tracking paused. Reconnect to keep counting steps.",
                tint: .accent
            )
        }
    }

    private func trackingBanner(iconName: String, message: String, tint: Color) -> some View {
        HStack(spacing: 9) {
            Image(systemName: iconName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)

            Text(message)
                .font(.montserratSemiBold(size: 12))
                .foregroundStyle(.white.opacity(0.82))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.white.opacity(0.09))
        )
        .accessibilityElement(children: .combine)
    }

    private var bottomControls: some View {
        VStack(spacing: 12) {
            Rectangle()
                .fill(.white.opacity(0.08))
                .frame(height: 1)

            switch viewModel.phase {
            case .idle:
                Color.clear
                    .frame(height: 1)

            case .recording:
                endAttemptButton

            case .saving:
                ProgressView()
                    .tint(.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)

            case .saved:
                liveSessionButton(title: "Done") {
                    dismiss()
                }

            case .failed(let message):
                VStack(spacing: 12) {
                    Text(message)
                        .font(.montserratMedium(size: 15))
                        .foregroundStyle(Color.red.opacity(0.9))
                        .multilineTextAlignment(.center)

                    liveSessionButton(title: "Close") {
                        dismiss()
                    }
                }
            }
        }
    }

    private var endAttemptButton: some View {
        liveSessionButton(title: "End attempt") {
            presentEndAttemptOptions()
        }
    }

    private var endAttemptOverlay: some View {
        ZStack {
            Color.black
                .opacity(0.64)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(endAttemptTitle)
                        .font(.montserratBold(size: 24))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(endAttemptMessage)
                        .font(.montserratMedium(size: 15))
                        .foregroundStyle(.white.opacity(0.68))
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(spacing: 10) {
                    if showingProgressEndOptions {
                        endAttemptOverlayButton(
                            title: "Save progress",
                            style: .primary
                        ) {
                            Task {
                                await finishAndSave(reason: .userStopped)
                            }
                        }
                    }

                    endAttemptOverlayButton(
                        title: "Keep climbing",
                        style: .secondary
                    ) {
                        dismissEndAttemptOptions()
                    }

                    endAttemptOverlayButton(
                        title: "Discard attempt",
                        style: .destructive
                    ) {
                        Task {
                            await discardAndDismiss()
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 350)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color(red: 0.07, green: 0.08, blue: 0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(Color.accent.opacity(0.26), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.48), radius: 30, x: 0, y: 18)
            .padding(.horizontal, 24)
        }
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
        .zIndex(30)
        .accessibilityElement(children: .contain)
    }

    private func liveSessionButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.montserratBold(size: 14))
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .frame(height: 42)
                .background(
                    Capsule()
                        .fill(Color.accent)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var stepSyncInputSteps: Int? {
        Int(stepSyncValue)
    }

    private var endAttemptTitle: String {
        if showingZeroStepEndOptions {
            return "No Steps Recorded"
        }

        return viewModel.mode.isLandmarkClimb ? "End Attempt?" : "End Session?"
    }

    private var endAttemptMessage: String {
        if showingZeroStepEndOptions {
            return viewModel.mode.isLandmarkClimb
                ? "No steps have been recorded for this climb. Keep climbing or discard the attempt."
                : "No steps have been recorded for this session. Keep climbing or discard it."
        }

        let steps = viewModel.totalRecordedSteps.formatted()
        return viewModel.mode.isLandmarkClimb
            ? "\(steps) steps recorded. Save this progress or discard the attempt."
            : "\(steps) steps recorded. Save this session or discard it."
    }

    private var currentUserPhotoURL: URL? {
        if let cachedURL = UserDataRepository.shared.getCachedProfilePictureURL()
            .flatMap(URL.init(string:)) {
            return cachedURL
        }

        return Auth.auth().currentUser?.photoURL
    }

    private func runCountdownThenStart() async {
        guard !hasStartedRecording,
              viewModel.phase == .idle else { return }

        countdownValue = 3
        if !startsWithoutHeadphoneMotion {
            guard await headphoneSessionMayStart() else { return }
        }

        showingHeadphoneRequirement = false
        showingHeadphoneWarning = false
        showingMotionAccessRequirement = false
        viewModel.prepareBackgroundSessionForCountdown()

        for value in stride(from: 3, through: 1, by: -1) {
            countdownValue = value
            HapticsManager.shared.trigger(value == 1 ? .heavyImpact : .mediumImpact)

            do {
                try await Task.sleep(for: .seconds(1))
            } catch {
                return
            }
        }

        hasStartedRecording = true
        viewModel.start(modelContext: modelContext)
        await viewModel.refreshReplayLeaderboardIfNeeded(force: true)
    }

    /// Settles Motion & Fitness and the headphone check before the countdown. False when a screen
    /// now stands in front of it, or the screen went away.
    private func headphoneSessionMayStart() async -> Bool {
        // Motion & Fitness is settled before the countdown, so its alert meets a climber who is
        // still looking at the screen instead of one who has already started climbing.
        let motionAccess = await motionAccessGate.resolve()
        guard !Task.isCancelled else { return false }

        // Only a sample proves headphones are connected (`HeadphoneMotionPresenceProbe`). Asked
        // only once Motion & Fitness allows counting, because a refused stream is silent too, and
        // never when the server has switched the check off.
        let gate = presenceGateMode()
        var probe: HeadphoneMotionPresenceProbeResult?
        if gate.runsPresenceProbe, !motionAccess.blocksStepCounting {
            probe = await presenceProbe.probe()
            guard !Task.isCancelled else { return false }
        }
        viewModel.recordPresenceCheck(gate: gate, probe: probe)

        switch HeadphoneSessionStartRequirement(
            motionAccess: motionAccess,
            headphones: probe?.presence,
            gate: gate
        ) {
        case .motionAccessBlocked:
            showMotionAccessRequirement()
            return false
        case .headphonesRequired:
            showHeadphoneRequirement()
            return false
        case .headphonesNotDetected:
            showHeadphoneWarning()
            return false
        case .ready:
            return true
        }
    }

    private func showHeadphoneWarning() {
        countdownValue = 3
        showingHeadphoneWarning = true
        viewModel.cancelPreparedBackgroundSession()
        trackHeadphoneWarning(.shown)
    }

    /// The warning's way through: the countdown runs on the probe already recorded.
    private func startWithoutHeadphoneMotion() {
        trackHeadphoneWarning(.startAnyway)
        showingHeadphoneWarning = false
        startsWithoutHeadphoneMotion = true
        countdownValue = 3
        countdownRunID += 1
    }

    private func retryAfterHeadphoneWarning() {
        trackHeadphoneWarning(.tryAgain)
        retryHeadphoneCountdown()
    }

    private func closeHeadphoneWarning() {
        trackHeadphoneWarning(.close)
        dismiss()
    }

    private func trackHeadphoneWarning(_ action: HeadphoneStartWarningAnalyticsEvent.Action) {
        TelemetryManager.shared.track(
            HeadphoneStartWarningAnalyticsEvent.startWarned(
                mode: viewModel.mode.draftKind,
                action: action,
                gate: viewModel.presenceGateMode,
                probe: viewModel.presenceProbe
            )
        )
    }

    private func showHeadphoneRequirement() {
        countdownValue = 3
        showingHeadphoneRequirement = true
        viewModel.cancelPreparedBackgroundSession()

        guard !didTrackHeadphoneRequirement,
              let climb = viewModel.mode.climb else { return }
        didTrackHeadphoneRequirement = true
        TelemetryManager.shared.track(
            LiveClimbAnalyticsEvent.detailStartBlocked(
                climb: climb,
                entryPoint: viewModel.analyticsEntryPoint,
                reason: .headphonesUnavailable
            )
        )
    }

    private func showMotionAccessRequirement() {
        countdownValue = 3
        showingMotionAccessRequirement = true

        guard !didTrackMotionAccessRequirement,
              let climb = viewModel.mode.climb else { return }
        didTrackMotionAccessRequirement = true
        TelemetryManager.shared.track(
            LiveClimbAnalyticsEvent.detailStartBlocked(
                climb: climb,
                entryPoint: viewModel.analyticsEntryPoint,
                reason: .motionAccessDenied
            )
        )
    }

    /// Picks the countdown back up when the climber returns from Settings with access turned on.
    private func retryAfterMotionAccessChangeIfNeeded() {
        guard showingMotionAccessRequirement,
              !HeadphoneMotionAuthorizationState.current().blocksStepCounting else { return }

        showingMotionAccessRequirement = false
        countdownValue = 3
        countdownRunID += 1
    }

    private func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }

    /// Runs the whole start again, probe included: only a fresh sample proves the pair is back.
    private func retryHeadphoneCountdown() {
        showingHeadphoneRequirement = false
        showingHeadphoneWarning = false
        didTrackHeadphoneRequirement = false
        countdownValue = 3
        countdownRunID += 1
    }

    private func registerLiveActivityControls() {
        LiveClimbActivityCommandCenter.shared.register(
            sessionID: viewModel.liveActivitySessionID,
            registrationID: liveActivityControlRegistrationID
        ) { command in
            await handleLiveActivityCommand(command)
        }
    }

    private func handleLiveActivityCommand(_ command: LiveClimbActivityCommand) async {
        switch command {
        case .stop:
            await finishIfStepsRecorded(reason: .userStopped)
        }
    }

    private func presentEndAttemptOptions() {
        withAnimation(.smooth(duration: 0.18)) {
            if viewModel.totalRecordedSteps > 0 {
                showingProgressEndOptions = true
            } else {
                showingZeroStepEndOptions = true
            }
        }
    }

    private func finishIfStepsRecorded(reason: HeadphoneMotionSessionStopReason) async {
        guard viewModel.totalRecordedSteps > 0 else {
            return
        }

        await finishAndSave(reason: reason)
    }

    private func finishAndSave(reason: HeadphoneMotionSessionStopReason) async {
        dismissEndAttemptOptions(animated: false)
        await viewModel.finishAndSave(
            modelContext: modelContext,
            reason: reason
        )
    }

    private func discardAndDismiss() async {
        dismissEndAttemptOptions(animated: false)
        await viewModel.discard(modelContext: modelContext)
        dismiss()
    }

    private func dismissEndAttemptOptions(animated: Bool = true) {
        let updates = {
            showingZeroStepEndOptions = false
            showingProgressEndOptions = false
        }

        if animated {
            withAnimation(.smooth(duration: 0.16), updates)
        } else {
            updates()
        }
    }

    private func endAttemptOverlayButton(
        title: String,
        style: EndAttemptOverlayButtonStyle,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.montserratBold(size: 15))
                .foregroundStyle(style.foregroundStyle)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(
                    Capsule()
                        .fill(style.backgroundStyle)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var headphoneRequiredOverlay: some View {
        liveClimbFullScreenOverlay(
            iconName: "airpodspro",
            title: "Headphones required",
            message: viewModel.mode.isLandmarkClimb
                ? "Ascend counts your steps from motion sensors in your AirPods or Beats. An Apple Watch or phone won't track a climb. Connect a compatible pair to start this live climb."
                : "Ascend counts your steps from motion sensors in your AirPods or Beats. An Apple Watch or phone won't track a session. Connect a compatible pair to start climbing.",
            primaryTitle: "Try Again",
            primaryAction: retryHeadphoneCountdown,
            secondaryTitle: "Close",
            secondaryAction: { dismiss() },
            links: [
                LiveClimbOverlayLink(title: "See compatible headphones", action: presentCompatibleHeadphones),
            ]
        )
    }

    /// The `warn` mode's answer to a probe that saw nothing: the climber's pair may be fine and
    /// simply quiet, so they are told and still get to climb.
    private var headphoneWarningOverlay: some View {
        liveClimbFullScreenOverlay(
            iconName: "airpodspro",
            title: "No headphone motion",
            message: "Ascend counts your steps from motion sensors in your AirPods or Beats, and none has come through. Connect a compatible pair to this iPhone or start anyway.",
            primaryTitle: "Start Anyway",
            primaryAction: startWithoutHeadphoneMotion,
            secondaryTitle: "Try Again",
            secondaryAction: retryAfterHeadphoneWarning,
            links: [
                LiveClimbOverlayLink(title: "See compatible headphones", action: presentCompatibleHeadphones),
                LiveClimbOverlayLink(title: "Close", isQuiet: true, action: closeHeadphoneWarning),
            ]
        )
    }

    private var motionAccessRequiredOverlay: some View {
        liveClimbFullScreenOverlay(
            iconName: "figure.stair.stepper",
            title: "Motion & Fitness is off",
            message: viewModel.mode.isLandmarkClimb
                ? "Ascend counts your steps from your headphones' motion sensors. Turn on Motion & Fitness for Ascend in Settings to start this live climb."
                : "Ascend counts your steps from your headphones' motion sensors. Turn on Motion & Fitness for Ascend in Settings to start climbing.",
            primaryTitle: "Open Settings",
            primaryAction: openAppSettings,
            secondaryTitle: "Close",
            secondaryAction: { dismiss() }
        )
    }

    private func presentCompatibleHeadphones() {
        TelemetryManager.shared.track(
            LiveClimbAnalyticsEvent.headphoneHelpOpened(
                climb: viewModel.mode.climb,
                entryPoint: viewModel.analyticsEntryPoint,
                surface: .sessionGate
            )
        )
        showingCompatibleHeadphones = true
    }

    private func stepSyncOverlay(prompt: LiveStepSyncPrompt) -> some View {
        ZStack {
            Color.black
                .opacity(0.58)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("We detected a gap.")
                            .font(.montserratBold(size: 24))
                            .foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)

                        Text("Enter the step count currently showing on your stair stepper.")
                            .font(.montserratMedium(size: 14))
                            .foregroundStyle(.white.opacity(0.68))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 10) {
                        TextField("0", text: $stepSyncValue)
                            .keyboardType(.numberPad)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.montserratBold(size: 34))
                            .foregroundStyle(.white)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)

                        Text("steps")
                            .font(.montserratSemiBold(size: 14))
                            .foregroundStyle(.white.opacity(0.52))
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 72)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(.white.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(.white.opacity(0.14), lineWidth: 1)
                    )
                    .accessibilityLabel("Current machine steps")

                    VStack(spacing: 10) {
                        liveSessionButton(title: "Sync Current") {
                            guard let steps = stepSyncInputSteps else { return }
                            viewModel.syncCurrentMachineSteps(steps)
                        }
                        .disabled(stepSyncInputSteps == nil)
                        .opacity(stepSyncInputSteps == nil ? 0.55 : 1)

                        Button {
                            viewModel.skipStepSyncPrompt()
                        } label: {
                            Text("Skip")
                                .font(.montserratBold(size: 14))
                                .foregroundStyle(.white.opacity(0.78))
                                .frame(maxWidth: .infinity)
                                .frame(height: 42)
                                .background(
                                    Capsule()
                                        .fill(.white.opacity(0.10))
                                )
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(22)
                .frame(maxWidth: 352)
                .background(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(Color(red: 0.07, green: 0.07, blue: 0.07))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(.white.opacity(0.12), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.42), radius: 22, x: 0, y: 14)
            }
            .padding(.horizontal, 22)
        }
        .accessibilityElement(children: .contain)
        .accessibilityHint("Ascend tracked \(prompt.detectedSteps) steps before the gap.")
    }

    private func liveClimbFullScreenOverlay(
        iconName: String,
        title: String,
        message: String,
        primaryTitle: String,
        primaryAction: @escaping () -> Void,
        secondaryTitle: String,
        secondaryAction: @escaping () -> Void,
        links: [LiveClimbOverlayLink] = []
    ) -> some View {
        ZStack {
            // Opaque: the countdown it stands in front of would otherwise show its numeral
            // through the scrim, right behind this overlay's copy.
            Color.black
                .ignoresSafeArea()

            VStack(spacing: 22) {
                Image(systemName: iconName)
                    .font(.system(size: 42, weight: .semibold))
                    .foregroundStyle(.accent)
                    .frame(width: 72, height: 72)
                    .background(
                        Circle()
                            .fill(.white.opacity(0.08))
                    )

                VStack(spacing: 10) {
                    Text(title)
                        .font(.montserratBold(size: 28))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)

                    Text(message)
                        .font(.montserratMedium(size: 15))
                        .foregroundStyle(.white.opacity(0.68))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(spacing: 10) {
                    liveSessionButton(title: primaryTitle, action: primaryAction)

                    Button(action: secondaryAction) {
                        Text(secondaryTitle)
                            .font(.montserratBold(size: 14))
                            .foregroundStyle(.white.opacity(0.82))
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                            .background(
                                Capsule()
                                    .fill(.white.opacity(0.10))
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    ForEach(links) { link in
                        Button(action: link.action) {
                            Text(link.title)
                                .font(.montserratSemiBold(size: 13))
                                .foregroundStyle(link.isQuiet ? AnyShapeStyle(.white.opacity(0.68)) : AnyShapeStyle(.accent))
                                .frame(maxWidth: .infinity)
                                .frame(height: 38)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 30)
            .frame(maxWidth: 420)
        }
        .accessibilityElement(children: .contain)
    }
}

/// A text action under a full-screen overlay's two buttons.
private struct LiveClimbOverlayLink: Identifiable {
    let title: String
    /// Drawn in white rather than the accent, for a way out that is not a recommendation.
    var isQuiet = false
    let action: () -> Void

    var id: String { title }
}

#Preview {
    NavigationStack {
        LiveClimbSessionView(climb: .preview)
    }
    .environment(ModerationStore.shared)
    .preferredColorScheme(.dark)
}
