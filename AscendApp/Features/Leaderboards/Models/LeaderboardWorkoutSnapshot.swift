import Foundation

struct LeaderboardWorkoutSnapshot: Equatable, Sendable, Identifiable {
    let id: UUID
    let date: Date
    let duration: TimeInterval
    let steps: Int
    let floors: Int
    /// Whether the climb is on the boards at all. A climb the pace check or the sustained limit
    /// keeps off them adds nothing to the optimistic overlay, so a climber is never shown a total
    /// the server will not rank them on.
    let countsTowardLeaderboards: Bool
    /// How the numbers were come by, which is what the same-session rule weighs. Nil for a source
    /// that never competes.
    let sessionKind: SessionDedupe.Kind?

    init(
        id: UUID,
        date: Date,
        duration: TimeInterval,
        steps: Int,
        floors: Int,
        countsTowardLeaderboards: Bool = true,
        sessionKind: SessionDedupe.Kind? = .live
    ) {
        self.id = id
        self.date = date
        self.duration = duration
        self.steps = steps
        self.floors = floors
        self.countsTowardLeaderboards = countsTowardLeaderboards
        self.sessionKind = sessionKind
    }

    init(workout: Workout) {
        self.init(
            id: workout.id,
            date: workout.date,
            duration: workout.duration,
            steps: workout.steps,
            floors: workout.floors,
            countsTowardLeaderboards: workout.leaderboardStatus == .eligible
                && !ClimbPacePolicy.isOverSustainedLimit(
                    origin: workout.origin,
                    steps: workout.steps,
                    duration: workout.duration
                ),
            sessionKind: SessionDedupe.Kind(source: workout.source)
        )
    }

    /// The climbs a board total adds up: the ones that count, with a session recorded twice
    /// counted once, the way the server derives it (`SessionDedupe`).
    static func countingOnce(_ snapshots: [LeaderboardWorkoutSnapshot]) -> [LeaderboardWorkoutSnapshot] {
        let counting = snapshots.filter(\.countsTowardLeaderboards)
        let repeats = SessionDedupe.duplicates(in: counting.compactMap(\.session))
        return counting.filter { !repeats.contains($0.id.uuidString) }
    }

    private var session: SessionDedupe.Session? {
        sessionKind.map {
            SessionDedupe.Session(id: id.uuidString, kind: $0, start: date, duration: duration, steps: steps)
        }
    }

    var aggregate: LeaderboardAggregate {
        guard countsTowardLeaderboards else { return .zero }
        return LeaderboardAggregate(
            totalSteps: steps,
            totalFloors: floors,
            totalWorkouts: 1,
            totalDuration: duration
        )
    }
}
