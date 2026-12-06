@preconcurrency import CoreMotion
import Foundation
import os

/// Whether headphone motion actually reached Ascend just before a session's countdown.
enum HeadphoneMotionPresence: String, Codable, Equatable, Sendable {
    case receivingMotion = "receiving_motion"
    case noMotion = "no_motion"
}

/// What one pre-countdown probe saw. Stored with the climb (`HeadphoneMotionSessionDiagnostics`)
/// so a session that counted nothing can be explained from Firestore alone.
struct HeadphoneMotionPresenceProbeResult: Codable, Equatable, Sendable {
    let presence: HeadphoneMotionPresence
    /// Seconds from the probe starting the stream to its first motion sample; nil when none came.
    let firstMotionAfterSeconds: Double?
    /// The last stream error CoreMotion reported during the probe (`HeadphoneMotionStreamError`).
    let streamError: String?

    init(presence: HeadphoneMotionPresence, firstMotionAfterSeconds: Double?, streamError: String?) {
        self.presence = presence
        self.firstMotionAfterSeconds = firstMotionAfterSeconds.map { (($0 * 100).rounded()) / 100 }
        self.streamError = streamError
    }
}

/// Proves motion-capable headphones are connected by waiting for their first motion sample.
///
/// `CMHeadphoneMotionManager.isDeviceMotionAvailable` reports whether *this iPhone* supports
/// headphone motion, not whether headphones are connected: it is true on every iPhone with no
/// headphones anywhere near it. Ascend gated "Headphones required" on it, so the gate never fired,
/// and a climber with nothing connected climbed a whole Live Climb that counted nothing
/// (production, 2026-12-06: 144 s, 0 motion samples, no headphone audio route at start or save).
/// CoreMotion offers no query for "connected now", so the only proof is a sample: connected
/// AirPods deliver one within a fraction of a second of the stream starting.
///
/// Run it after `HeadphoneMotionAccessGate` has settled Motion & Fitness: until the climber answers
/// that alert, iOS holds every sample back and the probe would read "no motion" for the wrong
/// reason.
@MainActor
final class HeadphoneMotionPresenceProbe {
    static let pollInterval: Duration = .milliseconds(100)
    /// How long the stream may stay silent before the probe concludes nothing is connected. A
    /// connected pair answers within a fraction of a second; a session's own stall clock calls four
    /// silent seconds a dropout, and a climber facing an empty countdown should not wait that long.
    static let timeout: Duration = .seconds(3)

    private let makeManager: () -> any HeadphoneMotionManaging
    private let sleep: (Duration) async throws -> Void
    private let now: @Sendable () -> Date

    init(
        makeManager: @escaping () -> any HeadphoneMotionManaging = { CMHeadphoneMotionManager() },
        sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.makeManager = makeManager
        self.sleep = sleep
        self.now = now
    }

    /// Starts a throwaway stream, waits for its first sample, and stops it before returning.
    func probe() async -> HeadphoneMotionPresenceProbeResult {
        let observations = HeadphoneMotionProbeObservations()
        let manager = makeManager()
        let startedAt = now()
        manager.startDeviceMotionUpdates(
            to: OperationQueue(),
            withHandler: Self.observingHandler(observations, now: now)
        )
        defer { manager.stopDeviceMotionUpdates() }

        var waited: Duration = .zero
        while true {
            let snapshot = observations.snapshot
            if let firstMotionAt = snapshot.firstMotionAt {
                return HeadphoneMotionPresenceProbeResult(
                    presence: .receivingMotion,
                    firstMotionAfterSeconds: max(firstMotionAt.timeIntervalSince(startedAt), 0),
                    streamError: snapshot.lastError
                )
            }
            guard waited < Self.timeout else {
                return HeadphoneMotionPresenceProbeResult(
                    presence: .noMotion,
                    firstMotionAfterSeconds: nil,
                    streamError: snapshot.lastError
                )
            }
            do {
                try await sleep(Self.pollInterval)
            } catch {
                // Cancelled: the screen went away. Report what was seen; the caller checks for
                // cancellation before acting on it.
                return HeadphoneMotionPresenceProbeResult(
                    presence: observations.snapshot.firstMotionAt == nil ? .noMotion : .receivingMotion,
                    firstMotionAfterSeconds: nil,
                    streamError: observations.snapshot.lastError
                )
            }
            waited += Self.pollInterval
        }
    }

    /// Built outside the main actor on purpose: CoreMotion calls it on a background queue, and a
    /// closure formed in a main-actor context traps on that queue's isolation check.
    private nonisolated static func observingHandler(
        _ observations: HeadphoneMotionProbeObservations,
        now: @escaping @Sendable () -> Date
    ) -> CMHeadphoneMotionManager.DeviceMotionHandler {
        { motion, error in
            if let error {
                observations.record(error: HeadphoneMotionStreamError.name(for: error))
            } else if motion != nil {
                observations.recordMotion(at: now())
            }
        }
    }
}

/// Written from CoreMotion's queue and read from the main actor, so it sits behind a lock.
private final class HeadphoneMotionProbeObservations: Sendable {
    struct Snapshot {
        var firstMotionAt: Date?
        var lastError: String?
    }

    private let state = OSAllocatedUnfairLock(initialState: Snapshot())

    var snapshot: Snapshot {
        state.withLock { $0 }
    }

    func recordMotion(at date: Date) {
        state.withLock { state in
            if state.firstMotionAt == nil {
                state.firstMotionAt = date
            }
        }
    }

    func record(error: String) {
        state.withLock { $0.lastError = error }
    }
}

/// A low-cardinality name for a headphone motion stream error, safe to store and count.
enum HeadphoneMotionStreamError {
    static func name(for error: Error) -> String {
        let nsError = error as NSError
        guard nsError.domain == CMErrorDomain else {
            return "other"
        }
        switch CMError(rawValue: UInt32(nsError.code)) {
        case CMErrorNotAuthorized, CMErrorMotionActivityNotAuthorized:
            return "not_authorized"
        case CMErrorNotEntitled, CMErrorMotionActivityNotEntitled:
            return "not_entitled"
        case CMErrorNotAvailable, CMErrorMotionActivityNotAvailable:
            return "not_available"
        default:
            return "cm_\(nsError.code)"
        }
    }
}
