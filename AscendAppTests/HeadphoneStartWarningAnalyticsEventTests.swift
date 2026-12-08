import Foundation
import Testing

@testable import AscendApp

/// A climber who sees "No headphone motion" and leaves saves no climb, so `live_climb_start_warned`
/// is the only trace of that start that reaches analytics. Every answer carries the server's mode
/// and what the probe saw, and nothing that identifies the climber.
@Suite("The headphone warning is counted with the mode and the probe's verdict")
struct HeadphoneStartWarningAnalyticsEventTests {
    @Test(
        "Each answer to the warning is one event with its action",
        arguments: [
            (HeadphoneStartWarningAnalyticsEvent.Action.shown, "shown"),
            (.startAnyway, "start_anyway"),
            (.tryAgain, "try_again"),
            (.close, "close")
        ]
    )
    func actionMapping(action: HeadphoneStartWarningAnalyticsEvent.Action, expected: String) {
        let record = HeadphoneStartWarningAnalyticsEvent.startWarned(
            mode: .liveClimb,
            action: action,
            gate: .warn,
            probe: HeadphoneMotionPresenceProbeResult(
                presence: .noMotion,
                firstMotionAfterSeconds: nil,
                streamError: "not_available"
            )
        ).record

        #expect(record.name == "live_climb_start_warned")
        #expect(record.destinations == [.analytics])
        #expect(record.parameters == [
            "mode": .string("live_climb"),
            "action": .string(expected),
            "gate_mode": .string("warn"),
            "presence": .string("no_motion"),
            "stream_error": .string("not_available")
        ])
    }

    @Test(
        "Every session mode is named",
        arguments: [
            (ActiveHeadphoneWorkoutDraftKind.liveClimb, "live_climb"),
            (.justClimb, "just_climb"),
            (.routine, "routine")
        ]
    )
    func modeMapping(mode: ActiveHeadphoneWorkoutDraftKind, expected: String) {
        let record = HeadphoneStartWarningAnalyticsEvent.startWarned(
            mode: mode,
            action: .shown,
            gate: .warn,
            probe: nil
        ).record

        #expect(record.parameters["mode"] == .string(expected))
    }

    @Test("A probe with no stream error and a missing check are still told apart")
    func missingValues() {
        let quiet = HeadphoneStartWarningAnalyticsEvent.startWarned(
            mode: .routine,
            action: .close,
            gate: .warn,
            probe: HeadphoneMotionPresenceProbeResult(
                presence: .noMotion,
                firstMotionAfterSeconds: nil,
                streamError: nil
            )
        ).record
        #expect(quiet.parameters["presence"] == .string("no_motion"))
        #expect(quiet.parameters["stream_error"] == .string("none"))

        let unchecked = HeadphoneStartWarningAnalyticsEvent.startWarned(
            mode: .routine,
            action: .close,
            gate: nil,
            probe: nil
        ).record
        #expect(unchecked.parameters["gate_mode"] == .string("unknown"))
        #expect(unchecked.parameters["presence"] == .string("not_probed"))
        #expect(unchecked.parameters["stream_error"] == .string("none"))
    }

    @Test("The check a session recorded is what the event reports")
    @MainActor
    func reportsTheRecordedCheck() {
        let viewModel = ActiveRoutineViewModel(
            routine: Routine(
                name: "Warning Analytics Routine",
                source: .builtin,
                intervals: [RoutineInterval(duration: 60, intensityValue: 8, order: 0)],
                templateId: "warning_analytics_routine"
            ),
            leaderboardService: StubLiveReplayLeaderboardService(),
            motionSession: FakeHeadphoneMotionSession(),
            draftStore: ActiveHeadphoneWorkoutDraftStore(userDefaults: UserDefaults(suiteName: #function)!)
        )
        viewModel.recordPresenceCheck(
            gate: .warn,
            probe: HeadphoneMotionPresenceProbeResult(
                presence: .noMotion,
                firstMotionAfterSeconds: nil,
                streamError: "not_authorized"
            )
        )

        let record = HeadphoneStartWarningAnalyticsEvent.startWarned(
            mode: .routine,
            action: .startAnyway,
            gate: viewModel.presenceGateMode,
            probe: viewModel.presenceProbe
        ).record

        #expect(record.parameters["gate_mode"] == .string("warn"))
        #expect(record.parameters["presence"] == .string("no_motion"))
        #expect(record.parameters["stream_error"] == .string("not_authorized"))
    }
}
