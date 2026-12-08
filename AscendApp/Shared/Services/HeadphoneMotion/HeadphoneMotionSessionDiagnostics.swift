import Foundation

/// How a headphone session's motion stream behaved, stored with the climb
/// (`HeadphoneMotionWorkoutMetadata.motionDiagnostics`) so a climb that counted nothing can be
/// explained from its Firestore record alone.
///
/// Nothing here is personal: counts, durations, low-cardinality error names, the Motion & Fitness
/// answer, and the hardware model and OS version, which every crash reporter already collects.
/// A session resumed after the app was killed describes only the stretch since the resume.
struct HeadphoneMotionSessionDiagnostics: Codable, Equatable, Sendable {
    /// The Motion & Fitness answer when recording began and when it stopped.
    var motionAccessAtStart: HeadphoneMotionAuthorizationState?
    var motionAccessAtStop: HeadphoneMotionAuthorizationState?
    /// What the pre-countdown probe saw. Nil for a session that never ran one: a session resumed
    /// after the app was killed reopens without a countdown.
    var presenceProbe: HeadphoneMotionPresenceProbeResult?
    /// The server's ``HeadphonePresenceGateMode`` when the countdown began, which is what tells a
    /// probe switched `off` apart from a resumed session that never ran one, and a `warn` start
    /// that went ahead without motion apart from a `block` one that could not have.
    var presenceGateMode: HeadphonePresenceGateMode?
    /// Seconds from recording start to the first motion update; nil when none ever arrived.
    var firstMotionAfterSeconds: Double?
    /// CoreMotion's own connect and disconnect callbacks for motion-capable headphones.
    var headphoneConnectEvents = 0
    var headphoneDisconnectEvents = 0
    /// How many times the session restarted a silent or failing stream.
    var streamRestarts = 0
    /// Stream errors by `HeadphoneMotionStreamError` name.
    var streamErrors: [String: Int]?
    /// Whether motion was still arriving in the stall window before the climber stopped, or paused
    /// when the session ended while paused.
    var wasReceivingMotionAtStop = false
    /// `utsname.machine`, such as `iPhone17,1`: the exact model, which `UIDevice.model` is not.
    var deviceHardware: String?
    var osVersion: String?

    /// The probe's verdict, read as "motion-capable headphones were connected at start".
    var wasReceivingMotionAtStart: Bool? {
        presenceProbe.map { $0.presence == .receivingMotion }
    }

    mutating func recordStreamError(_ name: String) {
        var errors = streamErrors ?? [:]
        errors[name, default: 0] += 1
        streamErrors = errors
    }
}

/// Why a headphone session received no motion at all, classified at save from what the session
/// recorded, so the reason is a field rather than a deduction from five others.
enum HeadphoneMotionAbsenceReason: String, Codable, Equatable, Sendable {
    /// Motion & Fitness was off, so iOS refused the stream.
    case motionAccessOff = "motion_access_off"
    /// Motion & Fitness was never answered, so iOS held every sample back.
    case motionAccessUndetermined = "motion_access_undetermined"
    /// CoreMotion reported motion-capable headphones connecting, yet no sample arrived.
    case connectedWithoutMotion = "connected_without_motion"
    /// Headphones were playing audio, but nothing motion-capable ever connected: headphones
    /// without motion sensors, such as AirPods 2 or third-party earbuds.
    case headphonesWithoutMotion = "headphones_without_motion"
    /// No headphones were connected to this iPhone at start or at save.
    case noHeadphoneOutput = "no_headphone_output"
    case unknown

    /// Nil when motion arrived. Ordered from the most to the least certain cause.
    static func classify(
        sampleCount: Int,
        diagnostics: HeadphoneMotionSessionDiagnostics?,
        routeAtStart: HeadphoneAudioRouteSnapshot?,
        routeAtSave: HeadphoneAudioRouteSnapshot?
    ) -> HeadphoneMotionAbsenceReason? {
        guard sampleCount == 0 else { return nil }
        guard let diagnostics else { return .unknown }

        let accessAnswers = [diagnostics.motionAccessAtStart, diagnostics.motionAccessAtStop]
        if accessAnswers.contains(where: { $0?.blocksStepCounting == true }) {
            return .motionAccessOff
        }
        if accessAnswers.contains(.notDetermined) {
            return .motionAccessUndetermined
        }
        if diagnostics.headphoneConnectEvents > 0 {
            return .connectedWithoutMotion
        }

        let routes = [routeAtStart, routeAtSave].compactMap { $0 }
        if routes.contains(where: \.isHeadphoneClassOutputConnected) {
            return .headphonesWithoutMotion
        }
        if !routes.isEmpty {
            return .noHeadphoneOutput
        }
        return .unknown
    }
}

enum DeviceHardwareIdentifier {
    /// The model identifier (`iPhone17,1`); `x86_64` or `arm64` on a simulator.
    static let current: String = {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafeBytes(of: &systemInfo.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
    }()

    /// `ProcessInfo` rather than `UIDevice`, so it reads off the main actor.
    static let osVersion: String = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }()
}
