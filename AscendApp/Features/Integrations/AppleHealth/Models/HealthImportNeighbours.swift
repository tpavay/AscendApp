import Foundation

/// What the store already holds around a batch of Health workouts: read once, asked many times, so
/// a history of a thousand workouts costs one read of the climbs near it rather than a thousand.
struct HealthImportNeighbours {
    /// Climbs already carrying one of the batch's Health UUIDs: the dedupe that survives a
    /// reinstall, because `healthKitUUID` travels with a climb through the cloud backup.
    let climbIDsByHealthKitUUID: [String: UUID]
    /// Every climb running anywhere near the batch.
    let climbs: [SessionDedupe.Session]
    /// Headphone sessions that have not saved their climb yet - still recording, or waiting to be
    /// recovered after the app died.
    let unsavedLiveSessions: [DateInterval]

    private let liveClimbs: SessionDedupe.Index

    init(
        climbIDsByHealthKitUUID: [String: UUID],
        climbs: [SessionDedupe.Session],
        unsavedLiveSessions: [DateInterval]
    ) {
        self.climbIDsByHealthKitUUID = climbIDsByHealthKitUUID
        self.climbs = climbs
        self.unsavedLiveSessions = unsavedLiveSessions
        liveClimbs = SessionDedupe.Index(climbs.filter { $0.kind == .live })
    }

    /// Whether an Ascend live climb overlaps this workout's window by a minute or more.
    func overlapsLiveClimb(start: Date, end: Date) -> Bool {
        liveClimbs.contains(from: start, to: end) {
            AppleHealthImportPolicy.windowsOverlap(start, end, $0.start, $0.end)
        }
    }

    /// Whether a session that has not saved its climb yet covers this window by a minute or more.
    ///
    /// Such a workout is neither a climb nor an overlap yet: the live climb that will cover it
    /// does not exist until the session saves, so the workout waits and is checked again then.
    func overlapsUnsavedLiveSession(start: Date, end: Date) -> Bool {
        unsavedLiveSessions.contains {
            AppleHealthImportPolicy.windowsOverlap(start, end, $0.start, $0.end)
        }
    }
}
