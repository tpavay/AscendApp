import Foundation
import Testing
@testable import AscendApp

@MainActor
private final class ReportLog {
    var sent: [(identifier: String, userID: String)] = []
    var failures = 0
    var nextSendFails = false
}

private struct ReportRefused: Error {}

@MainActor
struct ClimberTimeZoneReporterTests {
    private func reporter(
        defaults: UserDefaults,
        zone: @escaping () -> TimeZone,
        log: ReportLog
    ) -> ClimberTimeZoneReporter {
        ClimberTimeZoneReporter(
            defaults: defaults,
            currentTimeZone: zone,
            send: { identifier, userID in
                if log.nextSendFails {
                    log.nextSendFails = false
                    throw ReportRefused()
                }
                log.sent.append((identifier, userID))
            },
            reportFailure: { _, _ in log.failures += 1 }
        )
    }

    private func freshDefaults() -> UserDefaults {
        let suite = "ClimberTimeZoneReporterTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test("The first launch reports the device's zone for the signed-in climber")
    func firstLaunchReports() async {
        let log = ReportLog()
        let subject = reporter(
            defaults: freshDefaults(),
            zone: { TimeZone(identifier: "Asia/Tokyo")! },
            log: log
        )

        await subject.reportIfChanged(userID: "climber-1")

        #expect(log.sent.map(\.identifier) == ["Asia/Tokyo"])
        #expect(log.sent.map(\.userID) == ["climber-1"])
    }

    @Test("A foreground in the same zone sends nothing")
    func unchangedZoneStaysQuiet() async {
        let log = ReportLog()
        let subject = reporter(
            defaults: freshDefaults(),
            zone: { TimeZone(identifier: "Europe/London")! },
            log: log
        )

        await subject.reportIfChanged(userID: "climber-1")
        await subject.reportIfChanged(userID: "climber-1")

        #expect(log.sent.count == 1)
    }

    @Test("Travelling to another zone reports the new one")
    func changedZoneReportsAgain() async {
        let log = ReportLog()
        var zone = "America/New_York"
        let subject = reporter(
            defaults: freshDefaults(),
            zone: { TimeZone(identifier: zone)! },
            log: log
        )

        await subject.reportIfChanged(userID: "climber-1")
        zone = "America/Los_Angeles"
        await subject.reportIfChanged(userID: "climber-1")

        #expect(log.sent.map(\.identifier) == ["America/New_York", "America/Los_Angeles"])
    }

    @Test("Another climber signing in on the same device reports for their own account")
    func newAccountReportsAgain() async {
        let log = ReportLog()
        let subject = reporter(
            defaults: freshDefaults(),
            zone: { TimeZone(identifier: "Australia/Sydney")! },
            log: log
        )

        await subject.reportIfChanged(userID: "climber-1")
        await subject.reportIfChanged(userID: "climber-2")

        #expect(log.sent.map(\.userID) == ["climber-1", "climber-2"])
    }

    @Test("A report that did not land is tried again on the next foreground")
    func failedReportRetries() async {
        let log = ReportLog()
        log.nextSendFails = true
        let subject = reporter(
            defaults: freshDefaults(),
            zone: { TimeZone(identifier: "Asia/Kolkata")! },
            log: log
        )

        await subject.reportIfChanged(userID: "climber-1")
        #expect(log.sent.isEmpty)
        #expect(log.failures == 1)

        await subject.reportIfChanged(userID: "climber-1")
        #expect(log.sent.map(\.identifier) == ["Asia/Kolkata"])
    }
}
