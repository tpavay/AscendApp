import Foundation

/// Tells the server which time zone the signed-in climber's clock is in.
///
/// The weekly and monthly recaps, the birthday greeting and the trial reminder all go out on the
/// climber's own morning, and the server can only know that morning if the app says where the
/// climber is. The push device registration carries a zone too, but only for a climber who allowed
/// notifications, so this report covers everyone. It runs on launch and on every foreground, and
/// only reaches the network when the zone or the account changed since the last report that
/// landed - a failed report is tried again next time.
@MainActor
final class ClimberTimeZoneReporter {
    static let shared = ClimberTimeZoneReporter()

    nonisolated static let eventType = "time_zone_observed"
    nonisolated static let acknowledgedReportKey = "climberTimeZoneReporter.acknowledgedReport"

    typealias Send = @MainActor (_ identifier: String, _ userID: String) async throws -> Void

    private let defaults: UserDefaults
    private let currentTimeZone: () -> TimeZone
    private let send: Send
    private let reportFailure: @MainActor (_ error: Error, _ userID: String) -> Void

    init(
        defaults: UserDefaults = .standard,
        currentTimeZone: @escaping () -> TimeZone = { TimeZone.current },
        send: @escaping Send = { identifier, userID in
            try await LifecycleEventRecorder.shared.recordTimeZone(identifier, expectedUserID: userID)
        },
        reportFailure: @escaping @MainActor (_ error: Error, _ userID: String) -> Void = { error, userID in
            LifecycleEventRecorder.handleRecordFailure(
                error,
                type: ClimberTimeZoneReporter.eventType,
                expectedUserID: userID,
                telemetry: .shared
            )
        }
    ) {
        self.defaults = defaults
        self.currentTimeZone = currentTimeZone
        self.send = send
        self.reportFailure = reportFailure
    }

    /// Sends the device's zone for this account unless the server already has exactly that.
    func reportIfChanged(userID: String) async {
        let identifier = currentTimeZone().identifier
        let report = Self.reportMarker(userID: userID, timeZoneIdentifier: identifier)
        guard defaults.string(forKey: Self.acknowledgedReportKey) != report else { return }

        do {
            try await send(identifier, userID)
            defaults.set(report, forKey: Self.acknowledgedReportKey)
        } catch {
            reportFailure(error, userID)
        }
    }

    /// Keyed by account as well as zone: a different climber signing in on this device has never
    /// told the server anything.
    nonisolated static func reportMarker(userID: String, timeZoneIdentifier: String) -> String {
        "\(userID)|\(timeZoneIdentifier)"
    }
}
