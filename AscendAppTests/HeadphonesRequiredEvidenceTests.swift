import Foundation
import SwiftData
import SwiftUI
import Testing

@testable import AscendApp

/// The production climber's path, end to end: a Live Climb or a routine opened with no headphones
/// connected. A simulator has no headphones, so the real `CMHeadphoneMotionManager` the probe
/// starts here is exactly that climber's iPhone - device support says yes, and no motion ever
/// arrives. Only the Motion & Fitness answer is supplied, because a simulator reports it refused
/// and the screen would stop at "Motion & Fitness is off" before ever asking about headphones.
///
/// Before the presence probe, the Monserrate screen counted down and started recording a climb
/// that could count nothing. Set to `block`, both screens now stop at "Headphones required" and
/// never start recording. Set to `warn` - the shipped mode - they say no headphone motion came
/// through and still let the climber start, keeping the probe's verdict with the session. Set to
/// `off`, they never probe and go straight to the countdown.
///
/// Photographed when `ASCEND_EVIDENCE_DIR` is set, and not drawn otherwise.
@MainActor
@Suite(.serialized, .hostsAWindow)
struct HeadphonesRequiredEvidenceTests {
    /// Motion & Fitness settles within `HeadphoneMotionAccessGate.unpromptedGrace` and the probe
    /// within `HeadphoneMotionPresenceProbe.timeout`; reads are spent until both have run.
    private static let readBudget = 900

    @Test("A Live Climb started with no headphones stops at Headphones required and never records")
    func liveClimbStopsWithoutHeadphones() async throws {
        let container = try Self.container()
        let climb = try #require(BundledClimbCatalog.climbs.first { $0.id == "monserrate" })
        let motionSession = FakeHeadphoneMotionSession()
        let viewModel = LiveClimbSessionViewModel(
            climb: climb,
            motionSession: motionSession,
            climbService: ClimbService(catalogRepository: StubClimbCatalogRepository(climbs: [climb])),
            leaderboardService: StubLiveReplayLeaderboardService(),
            heartRateMonitor: HeartRateMonitorService(userDefaults: Self.isolatedDefaults())
        )

        try await RenderedScreen.host(
            LiveClimbSessionView(viewModel: viewModel, motionAccessGate: Self.motionAllowed(), presenceGateMode: { .block })
                .environment(ModerationStore.shared)
                .modelContainer(container)
        ) { screen in
            let texts = try await screen.texts(reading: Self.readBudget) { texts in
                texts.contains { $0.text == "Headphones required" }
            }
            let copy = texts.map(\.text)
            #expect(copy.contains("Try Again"), "the climber can try again once a pair is in: \(copy)")
            #expect(copy.contains("See compatible headphones"), "\(copy)")
            #expect(motionSession.startRecordingCallCount == 0, "no climb was recorded without headphones")
            #expect(viewModel.presenceProbe?.presence == .noMotion)

            try screen.photograph(named: "headphones-required-live-climb")
        }
    }

    @Test("A routine started with no headphones stops at Headphones required and never records")
    func routineStopsWithoutHeadphones() async throws {
        let container = try Self.container()
        let routine = Routine(
            id: UUID(uuidString: "77777777-7777-7777-7777-777777777777")!,
            name: "Headphones Required Routine",
            source: .builtin,
            intervals: [RoutineInterval(duration: 60, intensityValue: 8, order: 0)],
            templateId: "headphones_required_routine"
        )
        let motionSession = FakeHeadphoneMotionSession()
        let viewModel = ActiveRoutineViewModel(
            routine: routine,
            leaderboardService: StubLiveReplayLeaderboardService(),
            motionSession: motionSession,
            draftStore: ActiveHeadphoneWorkoutDraftStore(userDefaults: Self.isolatedDefaults())
        )

        try await RenderedScreen.host(
            ActiveRoutineView(
                viewModel: viewModel,
                routine: routine,
                motionAccessGate: Self.motionAllowed(),
                presenceGateMode: { .block }
            )
                .environment(ModerationStore.shared)
                .modelContainer(container)
        ) { screen in
            let texts = try await screen.texts(reading: Self.readBudget) { texts in
                texts.contains { $0.text == "Headphones required" }
            }
            let copy = texts.map(\.text)
            #expect(copy.contains("Try Again"), "\(copy)")
            #expect(copy.contains("Close"), "\(copy)")
            #expect(copy.contains("See compatible headphones"), "\(copy)")
            #expect(motionSession.startRecordingCallCount == 0, "no routine was recorded without headphones")
            #expect(!viewModel.hasBegunSession)
            #expect(viewModel.presenceProbe?.presence == .noMotion)

            try screen.photograph(named: "headphones-required-routine")
        }
    }

    @Test("Try Again on a routine's Headphones required shows the countdown while it checks again")
    func routineTryAgainShowsThePreStartScreen() async throws {
        let container = try Self.container()
        let routine = Routine(
            id: UUID(uuidString: "88888888-8888-8888-8888-888888888888")!,
            name: "Try Again Routine",
            source: .builtin,
            intervals: [RoutineInterval(duration: 60, intensityValue: 8, order: 0)],
            templateId: "try_again_routine"
        )
        let motionSession = FakeHeadphoneMotionSession()
        let viewModel = ActiveRoutineViewModel(
            routine: routine,
            leaderboardService: StubLiveReplayLeaderboardService(),
            motionSession: motionSession,
            draftStore: ActiveHeadphoneWorkoutDraftStore(userDefaults: Self.isolatedDefaults())
        )

        try await RenderedScreen.host(
            ActiveRoutineView(
                viewModel: viewModel,
                routine: routine,
                motionAccessGate: Self.motionAllowed(),
                presenceGateMode: { .block }
            )
                .environment(ModerationStore.shared)
                .modelContainer(container)
        ) { screen in
            _ = try await screen.texts(reading: Self.readBudget) { texts in
                texts.contains { $0.text == "Headphones required" }
            }

            try activateAccessibilityElement(labelled: "Try Again", in: screen.window)

            let checking = try await screen.texts(reading: Self.readBudget) { texts in
                !texts.contains { $0.text == "Headphones required" } && texts.contains { $0.text == "3" }
            }
            #expect(!checking.contains { $0.text == "Headphones required" }, "\(checking.map(\.text))")
            #expect(checking.contains { $0.text == "3" }, "the routine's own pre-start countdown is on screen")

            _ = try await screen.texts(reading: Self.readBudget) { texts in
                texts.contains { $0.text == "Headphones required" }
            }
            #expect(motionSession.startRecordingCallCount == 0, "still nothing recorded without headphones")
            #expect(viewModel.presenceProbe?.presence == .noMotion)
        }
    }

    // MARK: - Warn, the shipped mode

    @Test("Warn: a Live Climb with no headphone motion says so, and Start Anyway still starts it")
    func liveClimbWarnsAndStartsAnyway() async throws {
        let container = try Self.container()
        let climb = try #require(BundledClimbCatalog.climbs.first { $0.id == "monserrate" })
        let motionSession = FakeHeadphoneMotionSession()
        let viewModel = Self.liveClimbViewModel(climb: climb, motionSession: motionSession)

        try await RenderedScreen.host(
            LiveClimbSessionView(viewModel: viewModel, motionAccessGate: Self.motionAllowed(), presenceGateMode: { .warn })
                .environment(ModerationStore.shared)
                .modelContainer(container)
        ) { screen in
            let texts = try await screen.texts(reading: Self.readBudget) { texts in
                texts.contains { $0.text == "No headphone motion" }
            }
            let copy = texts.map(\.text)
            #expect(copy.contains("Start Anyway"), "the climber can still start: \(copy)")
            #expect(copy.contains("Try Again"), "\(copy)")
            #expect(copy.contains("See compatible headphones"), "\(copy)")
            #expect(copy.contains("Close"), "\(copy)")
            #expect(!copy.contains("Headphones required"), "warn never shows the blocking screen: \(copy)")
            #expect(motionSession.startRecordingCallCount == 0, "nothing records until the climber chooses")
            #expect(viewModel.presenceGateMode == .warn)
            #expect(viewModel.presenceProbe?.presence == .noMotion)

            try screen.photograph(named: "headphone-warning-live-climb")

            try activateAccessibilityElement(labelled: "Start Anyway", in: screen.window)

            _ = try await screen.texts(reading: Self.readBudget) { _ in
                motionSession.startRecordingCallCount > 0
            }
            #expect(motionSession.startRecordingCallCount == 1, "Start Anyway started the climb")
            #expect(viewModel.presenceGateMode == .warn)
            #expect(
                viewModel.presenceProbe?.presence == .noMotion,
                "the climb keeps the probe's verdict, so a silent climb explains itself"
            )
        }
    }

    @Test("Warn: a routine with no headphone motion says so, and Start Anyway still starts it")
    func routineWarnsAndStartsAnyway() async throws {
        let container = try Self.container()
        let routine = Routine(
            id: UUID(uuidString: "99999999-9999-9999-9999-999999999999")!,
            name: "Headphone Warning Routine",
            source: .builtin,
            intervals: [RoutineInterval(duration: 60, intensityValue: 8, order: 0)],
            templateId: "headphone_warning_routine"
        )
        let motionSession = FakeHeadphoneMotionSession()
        let viewModel = Self.routineViewModel(routine: routine, motionSession: motionSession)

        try await RenderedScreen.host(
            ActiveRoutineView(
                viewModel: viewModel,
                routine: routine,
                motionAccessGate: Self.motionAllowed(),
                presenceGateMode: { .warn }
            )
            .environment(ModerationStore.shared)
            .modelContainer(container)
        ) { screen in
            let texts = try await screen.texts(reading: Self.readBudget) { texts in
                texts.contains { $0.text == "No headphone motion" }
            }
            let copy = texts.map(\.text)
            #expect(copy.contains("Start Anyway"), "\(copy)")
            #expect(copy.contains("Try Again"), "\(copy)")
            #expect(copy.contains("Close"), "\(copy)")
            #expect(copy.contains("See compatible headphones"), "\(copy)")
            #expect(!viewModel.hasBegunSession)
            #expect(viewModel.presenceGateMode == .warn)
            #expect(viewModel.presenceProbe?.presence == .noMotion)

            try screen.photograph(named: "headphone-warning-routine")

            try activateAccessibilityElement(labelled: "Start Anyway", in: screen.window)

            _ = try await screen.texts(reading: Self.readBudget) { _ in
                motionSession.startRecordingCallCount > 0
            }
            #expect(viewModel.hasBegunSession, "Start Anyway started the routine")
            #expect(motionSession.startRecordingCallCount == 1)
            #expect(viewModel.presenceProbe?.presence == .noMotion)
        }
    }

    // MARK: - Off

    @Test("Off: a Live Climb never probes and counts straight down")
    func liveClimbOffSkipsTheProbe() async throws {
        let container = try Self.container()
        let climb = try #require(BundledClimbCatalog.climbs.first { $0.id == "monserrate" })
        let motionSession = FakeHeadphoneMotionSession()
        let probeManager = FakeHeadphoneMotionManager()
        let viewModel = Self.liveClimbViewModel(climb: climb, motionSession: motionSession)

        try await RenderedScreen.host(
            LiveClimbSessionView(
                viewModel: viewModel,
                motionAccessGate: Self.motionAllowed(),
                presenceProbe: HeadphoneMotionPresenceProbe(makeManager: { probeManager }),
                presenceGateMode: { .off }
            )
            .environment(ModerationStore.shared)
            .modelContainer(container)
        ) { screen in
            let texts = try await screen.texts(reading: Self.readBudget) { _ in
                motionSession.startRecordingCallCount > 0
            }
            let copy = texts.map(\.text)
            #expect(motionSession.startRecordingCallCount == 1, "the climb started without a probe")
            #expect(probeManager.startDeviceMotionCallCount == 0, "off never starts the probe's stream")
            #expect(!copy.contains("No headphone motion"), "\(copy)")
            #expect(!copy.contains("Headphones required"), "\(copy)")
            #expect(viewModel.presenceGateMode == .off, "the climb says the check was off, not skipped by a resume")
            #expect(viewModel.presenceProbe == nil)
        }
    }

    @Test("Off: a routine never probes and starts at once")
    func routineOffSkipsTheProbe() async throws {
        let container = try Self.container()
        let routine = Routine(
            id: UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!,
            name: "Headphone Check Off Routine",
            source: .builtin,
            intervals: [RoutineInterval(duration: 60, intensityValue: 8, order: 0)],
            templateId: "headphone_check_off_routine"
        )
        let motionSession = FakeHeadphoneMotionSession()
        let probeManager = FakeHeadphoneMotionManager()
        let viewModel = Self.routineViewModel(routine: routine, motionSession: motionSession)

        try await RenderedScreen.host(
            ActiveRoutineView(
                viewModel: viewModel,
                routine: routine,
                motionAccessGate: Self.motionAllowed(),
                presenceProbe: HeadphoneMotionPresenceProbe(makeManager: { probeManager }),
                presenceGateMode: { .off }
            )
            .environment(ModerationStore.shared)
            .modelContainer(container)
        ) { screen in
            _ = try await screen.texts(reading: Self.readBudget) { _ in
                motionSession.startRecordingCallCount > 0
            }
            #expect(viewModel.hasBegunSession)
            #expect(motionSession.startRecordingCallCount == 1)
            #expect(probeManager.startDeviceMotionCallCount == 0, "off never starts the probe's stream")
            #expect(viewModel.presenceGateMode == .off)
            #expect(viewModel.presenceProbe == nil)
        }
    }

    // MARK: - Helpers

    private static func liveClimbViewModel(
        climb: Climb,
        motionSession: FakeHeadphoneMotionSession
    ) -> LiveClimbSessionViewModel {
        LiveClimbSessionViewModel(
            climb: climb,
            motionSession: motionSession,
            climbService: ClimbService(catalogRepository: StubClimbCatalogRepository(climbs: [climb])),
            leaderboardService: StubLiveReplayLeaderboardService(),
            heartRateMonitor: HeartRateMonitorService(userDefaults: isolatedDefaults())
        )
    }

    private static func routineViewModel(
        routine: Routine,
        motionSession: FakeHeadphoneMotionSession
    ) -> ActiveRoutineViewModel {
        ActiveRoutineViewModel(
            routine: routine,
            leaderboardService: StubLiveReplayLeaderboardService(),
            motionSession: motionSession,
            draftStore: ActiveHeadphoneWorkoutDraftStore(userDefaults: isolatedDefaults())
        )
    }

    private static func motionAllowed() -> HeadphoneMotionAccessGate {
        HeadphoneMotionAccessGate(authorization: { .authorized })
    }

    private static func isolatedDefaults() -> UserDefaults {
        let suiteName = "HeadphonesRequiredEvidenceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private static func container() throws -> ModelContainer {
        try RetainedModelContainer.inMemory(
            for: ActiveHeadphoneWorkoutDraft.self, Workout.self, WorkoutSourceLink.self,
            WorkoutParticipation.self, ClimbAttempt.self, BestEffortCacheEntry.self,
            BestEffortCacheMetadata.self, Routine.self
        )
    }
}
