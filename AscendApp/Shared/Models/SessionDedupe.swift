import Foundation

/// When two climbs are two records of one session, and which of them counts.
///
/// One session can reach Ascend more than once: a watch and a gym app each saving it to Health, an
/// app saving it twice, or a climber typing a climb their watch also recorded. `functions/src/sessionDedupe.ts`
/// applies the same rule to the stored climbs when it derives the leaderboards, and
/// `SharedTestVectors/session-dedupe-vector.json` holds the two to the same answers.
///
/// Every pass sorts by start and compares a climb only with the few still running when it starts, so
/// the cost grows with the number of climbs, not with its square.
enum SessionDedupe {
    /// How a climb's numbers were come by. Declared in the order they are believed.
    enum Kind: Int, Equatable, Sendable {
        /// Recorded by Ascend's own sensor.
        case live
        /// Brought in from Apple Health, or a legacy Hevy row.
        case imported
        /// Typed in by the climber.
        case typed

        init?(source: WorkoutSource) {
            switch source {
            case .headphoneMotion: self = .live
            case .appleHealth, .hevy: self = .imported
            case .manual: self = .typed
            case .garmin, .fitbit: return nil
            }
        }
    }

    struct Session: Equatable, Sendable {
        let id: String
        let kind: Kind
        let start: Date
        let duration: TimeInterval
        let steps: Int

        var end: Date { start.addingTimeInterval(duration) }
    }

    /// Two climbs sharing less than this are neighbours, not one session.
    static let minimumOverlap: TimeInterval = 60

    /// The share of the shorter climb two unmeasured records must have in common.
    static let minimumShare = 0.5

    /// Whether two climbs are records of one session.
    ///
    /// - Two live climbs never are: Ascend recorded each.
    /// - An import overlapping a live climb at all (a minute or more) is that climb.
    /// - A typed climb is a live one only when the live climb covers half of what was typed:
    ///   headphones that die early leave a short live climb beside the whole session typed in, and
    ///   most of that typed session was never recorded.
    /// - Any two unmeasured records need half of the shorter in common.
    /// - Two typed climbs must also say the same steps and the same length. A typed start is only
    ///   what the climber picked, and the screen offers "now", so two honest climbs typed one after
    ///   the other overlap; the same entry saved twice does not differ in its numbers.
    static func isSameSession(_ first: Session, _ second: Session) -> Bool {
        if first.kind == .live, second.kind == .live { return false }
        let overlap = min(first.end, second.end).timeIntervalSince(max(first.start, second.start))
        guard overlap >= minimumOverlap else { return false }

        if first.kind == .live || second.kind == .live {
            let other = first.kind == .live ? second : first
            return other.kind == .imported || overlap >= other.duration * minimumShare
        }
        guard overlap >= min(first.duration, second.duration) * minimumShare else { return false }
        if first.kind == .typed, second.kind == .typed {
            return first.steps == second.steps && abs(first.duration - second.duration) < 1
        }
        return true
    }

    /// Whether `first` is the record to keep: measured before imported before typed, then the one
    /// with steps, then the longer, then the fewer steps, then the smaller id.
    static func outranks(_ first: Session, _ second: Session) -> Bool {
        if first.kind != second.kind { return first.kind.rawValue < second.kind.rawValue }
        if (first.steps > 0) != (second.steps > 0) { return first.steps > 0 }
        if first.duration != second.duration { return first.duration > second.duration }
        if first.steps != second.steps { return first.steps < second.steps }
        return first.id < second.id
    }

    /// The ids of the records that are a second copy of a session another record already holds.
    /// The same answer whatever order the sessions arrive in.
    static func duplicates(in sessions: [Session]) -> Set<String> {
        let ordered = sessions.sorted(by: startsBefore)
        let live = Index(ordered.filter { $0.kind == .live })

        // Live climbs first, so a record a live climb covers never gets to displace anything.
        var losers = Set<String>()
        var running: [Session] = []
        for session in ordered where session.kind != .live {
            if live.holdsSameSession(as: session) {
                losers.insert(session.id)
                continue
            }
            running.removeAll { $0.end.timeIntervalSince(session.start) < minimumOverlap }
            let rivals = running.filter { isSameSession($0, session) }
            if rivals.contains(where: { outranks($0, session) }) {
                losers.insert(session.id)
                continue
            }
            if !rivals.isEmpty {
                let beaten = Set(rivals.map(\.id))
                losers.formUnion(beaten)
                running.removeAll { beaten.contains($0.id) }
            }
            running.append(session)
        }
        return losers
    }

    /// The ids of the incoming records that must not become climbs: the session is already a climb,
    /// which always stands, or another incoming record of it ranks higher.
    static func duplicates(among incoming: [Session], alreadyHeld stored: [Session]) -> Set<String> {
        let held = Index(stored)
        let repeats = Set(incoming.filter { held.holdsSameSession(as: $0) }.map(\.id))
        return repeats.union(duplicates(in: incoming.filter { !repeats.contains($0.id) }))
    }

    private static func startsBefore(_ first: Session, _ second: Session) -> Bool {
        first.start == second.start ? first.id < second.id : first.start < second.start
    }

    /// Sessions held sorted by start, so one window is answered without walking them all.
    struct Index: Sendable {
        private let sorted: [Session]
        private let longest: TimeInterval

        init(_ sessions: [Session]) {
            sorted = sessions.sorted { $0.start < $1.start }
            longest = sessions.map(\.duration).max() ?? 0
        }

        /// Whether any session running during `start`...`end` satisfies `matches`.
        func contains(from start: Date, to end: Date, where matches: (Session) -> Bool) -> Bool {
            let earliest = start.addingTimeInterval(-longest)
            var low = 0
            var high = sorted.count
            while low < high {
                let middle = (low + high) / 2
                if sorted[middle].start < earliest { low = middle + 1 } else { high = middle }
            }
            var index = low
            while index < sorted.count, sorted[index].start < end {
                if matches(sorted[index]) { return true }
                index += 1
            }
            return false
        }

        func holdsSameSession(as session: Session) -> Bool {
            contains(from: session.start, to: session.end) {
                $0.id != session.id && SessionDedupe.isSameSession($0, session)
            }
        }
    }
}

extension SessionDedupe.Session {
    /// A Health workout as the climb it would become.
    init(snapshot: HealthWorkoutSnapshot) {
        self.init(
            id: snapshot.uuid.uuidString,
            kind: .imported,
            start: snapshot.startDate,
            duration: snapshot.duration,
            steps: AppleHealthImportPolicy.importableSteps(snapshot.steps, duration: snapshot.duration) ?? 0
        )
    }

    /// A filed Health workout as the climb it would become.
    @MainActor
    init(record: HealthWorkoutRecord) {
        self.init(
            id: record.workoutUUID,
            kind: .imported,
            start: record.startDate,
            duration: record.durationSeconds,
            steps: record.importableSteps ?? 0
        )
    }
}
