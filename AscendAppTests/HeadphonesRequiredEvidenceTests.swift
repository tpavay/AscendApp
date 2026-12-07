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
/// that could count nothing. Now both screens stop at "Headphones required" and never start
/// recording.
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
            LiveClimbSessionView(viewModel: viewModel, motionAccessGate: Self.motionAllowed())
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
            ActiveRoutineView(viewModel: viewModel, routine: routine, motionAccessGate: Self.motionAllowed())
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
            ActiveRoutineView(viewModel: viewModel, routine: routine, motionAccessGate: Self.motionAllowed())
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

    // MARK: - Helpers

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
