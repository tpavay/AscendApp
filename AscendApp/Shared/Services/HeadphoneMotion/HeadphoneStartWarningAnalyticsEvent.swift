import Foundation

/// The trace of the `warn` mode's "No headphone motion" screen, the counterpart of the `block`
/// mode's `live_climb_start_blocked`: one event when the screen appears and one for the climber's
/// answer, so a climber who saw the warning and left without a climb is still counted.
///
/// Named `live_climb_start_warned` for every mode, with `mode` as a property, so one Mixpanel
/// report covers Live Climb, Just Climb and Routines alike.
enum HeadphoneStartWarningAnalyticsEvent: TelemetryEvent {
    enum Action: String, Sendable {
        case shown
        case startAnyway = "start_anyway"
        case tryAgain = "try_again"
        case close
    }

    case startWarned(
        mode: ActiveHeadphoneWorkoutDraftKind,
        action: Action,
        gate: HeadphonePresenceGateMode?,
        probe: HeadphoneMotionPresenceProbeResult?
    )

    var record: TelemetryRecord {
        switch self {
        case .startWarned(let mode, let action, let gate, let probe):
            return TelemetryRecord(
                name: "live_climb_start_warned",
                parameters: [
                    "mode": .string(mode.rawValue),
                    "action": .string(action.rawValue),
                    "gate_mode": .string(gate?.rawValue ?? "unknown"),
                    "presence": .string(probe?.presence.rawValue ?? "not_probed"),
                    "stream_error": .string(probe?.streamError ?? "none")
                ]
            )
        }
    }
}
