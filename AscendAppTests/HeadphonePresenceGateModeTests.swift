import Foundation
import Testing

@testable import AscendApp

/// The headphone presence check (`HeadphoneMotionPresenceProbe`) is controlled from the server:
/// `block` stops a start that saw no motion, `warn` says so and lets the climber start anyway, and
/// `off` skips the wait. A probe can read "no motion" for a climber whose pair works, so the check
/// ships at `warn` and nothing short of an operator publishing `block` locks anybody out.
@Suite("The headphone check is set from the server and never blocks by default")
struct HeadphonePresenceGateModeTests {
    @Test("A device Remote Config has never answered warns, never blocks")
    func unansweredDefaultsToWarn() {
        #expect(HeadphonePresenceGateMode.shippedDefault == .warn)
        #expect(RemoteConfigSetting.headphonePresenceGateMode.shippedDefault == "warn")
        #expect(HeadphonePresenceGateMode(remoteValue: nil) == .warn)
        #expect(HeadphonePresenceGateMode.current(reader: UnansweredSettingReader()) == .warn)
    }

    @Test(
        "A published value picks its mode, and anything unreadable warns",
        arguments: [
            ("block", HeadphonePresenceGateMode.block),
            ("warn", .warn),
            ("off", .off),
            (" BLOCK\n", .block),
            ("Off", .off),
            ("", .warn),
            ("true", .warn),
            ("false", .warn),
            ("blocking", .warn),
            ("0", .warn)
        ]
    )
    func publishedValue(value: String, expected: HeadphonePresenceGateMode) {
        #expect(HeadphonePresenceGateMode(remoteValue: value) == expected)
        #expect(HeadphonePresenceGateMode.current(reader: PublishedSettingReader(value: value)) == expected)
    }

    @Test("Only off skips the probe")
    func onlyOffSkipsTheProbe() {
        #expect(HeadphonePresenceGateMode.block.runsPresenceProbe)
        #expect(HeadphonePresenceGateMode.warn.runsPresenceProbe)
        #expect(!HeadphonePresenceGateMode.off.runsPresenceProbe)
    }

    @Test(
        "No motion blocks only in block, warns in warn, and starts in off",
        arguments: [
            (HeadphonePresenceGateMode.block, HeadphoneSessionStartRequirement.headphonesRequired),
            (.warn, .headphonesNotDetected),
            (.off, .ready)
        ]
    )
    func noMotionPerMode(gate: HeadphonePresenceGateMode, expected: HeadphoneSessionStartRequirement) {
        #expect(
            HeadphoneSessionStartRequirement(motionAccess: .authorized, headphones: .noMotion, gate: gate)
                == expected
        )
    }

    @Test("Motion, or no probe at all, starts in every mode", arguments: HeadphonePresenceGateMode.allCases)
    func motionStartsInEveryMode(gate: HeadphonePresenceGateMode) {
        #expect(
            HeadphoneSessionStartRequirement(motionAccess: .authorized, headphones: .receivingMotion, gate: gate)
                == .ready
        )
        #expect(HeadphoneSessionStartRequirement(motionAccess: .authorized, headphones: nil, gate: gate) == .ready)
    }

    @Test("Motion & Fitness off still sends the climber to Settings in every mode", arguments: HeadphonePresenceGateMode.allCases)
    func motionAccessOutranksTheMode(gate: HeadphonePresenceGateMode) {
        #expect(
            HeadphoneSessionStartRequirement(motionAccess: .denied, headphones: nil, gate: gate)
                == .motionAccessBlocked
        )
    }

    @Test("A saved session says which mode its start ran under")
    func diagnosticsKeepTheMode() throws {
        var diagnostics = HeadphoneMotionPresenceTests.diagnostics()
        diagnostics.presenceGateMode = .warn
        let metadata = HeadphoneMotionWorkoutMetadata(
            sampleCount: 0,
            climbId: "monserrate",
            targetStepCount: 3_300,
            stopReason: .userStopped,
            didHeadphoneMotionDataFlow: false,
            motionDiagnostics: diagnostics
        )

        let json = try #require(metadata.jsonString)
        #expect(json.contains("\"presenceGateMode\":\"warn\""))
        #expect(json.contains("\"presence\":\"no_motion\""))
        let decoded = try #require(HeadphoneMotionWorkoutMetadata.decode(from: json))
        #expect(decoded.motionDiagnostics?.presenceGateMode == .warn)
        #expect(decoded.noMotionReason != nil, "a warn start that got nothing still says why")
    }

    @Test("A climb saved before the mode existed still decodes")
    func olderDiagnosticsDecode() throws {
        let metadata = HeadphoneMotionWorkoutMetadata(
            sampleCount: 0,
            climbId: "monserrate",
            targetStepCount: 3_300,
            stopReason: .userStopped,
            didHeadphoneMotionDataFlow: false,
            motionDiagnostics: HeadphoneMotionPresenceTests.diagnostics()
        )
        let json = try #require(metadata.jsonString)
        #expect(!json.contains("presenceGateMode"))

        let decoded = try #require(HeadphoneMotionWorkoutMetadata.decode(from: json))
        #expect(decoded.motionDiagnostics?.presenceGateMode == nil)
    }

    @Test("The diagnostic log names the mode and what the probe saw")
    func diagnosticDetails() {
        let silent = HeadphoneMotionPresenceProbeResult(
            presence: .noMotion,
            firstMotionAfterSeconds: nil,
            streamError: "not_available"
        )
        #expect(
            HeadphonePresenceGateMode.warn.diagnosticDetails(probe: silent)
                == ["gate": "warn", "presence": "no_motion", "streamError": "not_available"]
        )

        let flowing = HeadphoneMotionPresenceProbeResult(
            presence: .receivingMotion,
            firstMotionAfterSeconds: 0.3,
            streamError: nil
        )
        #expect(
            HeadphonePresenceGateMode.block.diagnosticDetails(probe: flowing)
                == ["gate": "block", "presence": "receiving_motion", "firstMotionAfterSeconds": "0.3"]
        )
        #expect(
            HeadphonePresenceGateMode.off.diagnosticDetails(probe: nil)
                == ["gate": "off", "presence": "not_probed"]
        )
    }
}

/// Answers the way `FirebaseRemoteConfigSettingReader` does for a key the backend never sent.
private struct UnansweredSettingReader: RemoteConfigSettingReading {
    func integer(_ setting: RemoteConfigSetting) -> Int { Int(setting.shippedDefault) ?? 0 }
    func string(_ setting: RemoteConfigSetting) -> String { setting.shippedDefault }
}

private struct PublishedSettingReader: RemoteConfigSettingReading {
    let value: String

    func integer(_ setting: RemoteConfigSetting) -> Int { Int(value) ?? 0 }
    func string(_ setting: RemoteConfigSetting) -> String { value }
}
