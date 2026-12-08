import Foundation

/// What the pre-countdown headphone check does when no motion arrives, set from the server
/// (`RemoteConfigSetting.headphonePresenceGateMode`).
///
/// `HeadphoneMotionPresenceProbe` proves headphones are connected by waiting for one sample, and a
/// probe can read "no motion" for a climber whose pair works: a pair connected to another device,
/// a model that answers late, a stream iOS is still holding back. An iOS binary cannot be rolled
/// back, so how hard the check stops a climber is an operator's call that moves without a release,
/// and it never locks anybody out unless an operator chose that.
enum HeadphonePresenceGateMode: String, Codable, CaseIterable, Equatable, Sendable {
    /// No motion stops the start at "Headphones required" until a sample arrives.
    case block
    /// No motion says so, and the climber can start anyway. The probe result is kept with the
    /// session either way, so a silent climb still explains itself.
    case warn
    /// No probe and no wait: the countdown starts as soon as Motion & Fitness allows counting.
    case off

    /// The mode for a device Remote Config has never answered, and for any value this build does
    /// not recognise. It is the one mode that neither blocks a climber nor drops the probe's
    /// evidence, so a missing, unreadable or mistyped parameter can never lock anybody out.
    static let shippedDefault: HeadphonePresenceGateMode = .warn

    /// Parses the published value, tolerating case and surrounding whitespace; anything else is
    /// ``shippedDefault``.
    init(remoteValue: String?) {
        let normalized = remoteValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        self = normalized.flatMap(HeadphonePresenceGateMode.init(rawValue:)) ?? Self.shippedDefault
    }

    /// The mode the server currently asks for, read fresh at every start so a change reaches the
    /// next countdown without a relaunch.
    static func current(
        reader: any RemoteConfigSettingReading = FirebaseRemoteConfigSettingReader()
    ) -> HeadphonePresenceGateMode {
        HeadphonePresenceGateMode(remoteValue: reader.string(.headphonePresenceGateMode))
    }

    /// Whether the start waits for `HeadphoneMotionPresenceProbe`.
    var runsPresenceProbe: Bool {
        self != .off
    }
}

extension HeadphonePresenceGateMode {
    /// The diagnostic log entry for one pre-countdown check. A climber who sees the warning and
    /// leaves saves no climb, so this is the only record of that check.
    func diagnosticDetails(probe: HeadphoneMotionPresenceProbeResult?) -> [String: String] {
        var details = [
            "gate": rawValue,
            "presence": probe?.presence.rawValue ?? "not_probed",
        ]
        if let firstMotionAfterSeconds = probe?.firstMotionAfterSeconds {
            details["firstMotionAfterSeconds"] = String(firstMotionAfterSeconds)
        }
        if let streamError = probe?.streamError {
            details["streamError"] = streamError
        }
        return details
    }
}
