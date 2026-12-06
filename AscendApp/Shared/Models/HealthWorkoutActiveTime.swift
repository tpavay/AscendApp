import Foundation

/// The time a Health workout was actually running: its start to its end with the pauses cut out.
///
/// Steps walked while a watch was paused are not steps of the climb, and the climb's own duration
/// already leaves that time out, so counting them would inflate both the total and the pace.
enum HealthWorkoutActiveTime {
    /// A pause or a resume a workout recorded, with no HealthKit type in sight.
    struct Event: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case pause
            case resume
            case motionPaused
            case motionResumed
        }

        let kind: Kind
        let date: Date
    }

    /// How far the time the events leave may fall short of the workout's own duration before the
    /// events are taken to mean something other than a pause.
    static let durationTolerance: TimeInterval = 60

    /// The segments to count steps over, oldest first.
    ///
    /// `duration` is Health's own statement of how long the workout ran, and it is what the events
    /// are checked against: auto-pause events a writing app did not take out of the duration must
    /// not take time out of the count either. Events that cannot be reconciled with it are ignored
    /// and the whole window is counted.
    static func segments(start: Date, end: Date, duration: TimeInterval, events: [Event]) -> [DateInterval] {
        guard end > start else { return [] }
        let whole = DateInterval(start: start, end: end)
        guard !events.isEmpty else { return [whole] }

        let manual = pauses(in: whole, events: events, opening: .pause, closing: .resume)
        let motion = pauses(in: whole, events: events, opening: .motionPaused, closing: .motionResumed)

        for paused in [manual + motion, manual] where !paused.isEmpty {
            let running = subtracting(paused, from: whole)
            let runningTime = running.reduce(0) { $0 + $1.duration }
            if !running.isEmpty, runningTime + durationTolerance >= duration {
                return running
            }
        }
        return [whole]
    }

    /// The paused stretches one pair of event kinds describes, clipped to the workout. A pause with
    /// no resume runs to the end.
    private static func pauses(
        in window: DateInterval,
        events: [Event],
        opening: Event.Kind,
        closing: Event.Kind
    ) -> [DateInterval] {
        var paused: [DateInterval] = []
        var openedAt: Date?
        for event in events.sorted(by: { $0.date < $1.date }) {
            if event.kind == opening {
                openedAt = openedAt ?? event.date
            } else if event.kind == closing, let start = openedAt {
                append(from: start, to: event.date, within: window, into: &paused)
                openedAt = nil
            }
        }
        if let openedAt {
            append(from: openedAt, to: window.end, within: window, into: &paused)
        }
        return paused
    }

    private static func append(from start: Date, to end: Date, within window: DateInterval, into list: inout [DateInterval]) {
        let clippedStart = max(start, window.start)
        let clippedEnd = min(end, window.end)
        guard clippedEnd > clippedStart else { return }
        list.append(DateInterval(start: clippedStart, end: clippedEnd))
    }

    private static func subtracting(_ paused: [DateInterval], from window: DateInterval) -> [DateInterval] {
        var running: [DateInterval] = []
        var cursor = window.start
        for pause in paused.sorted(by: { $0.start < $1.start }) {
            if pause.start > cursor {
                running.append(DateInterval(start: cursor, end: pause.start))
            }
            cursor = max(cursor, pause.end)
        }
        if window.end > cursor {
            running.append(DateInterval(start: cursor, end: window.end))
        }
        return running
    }
}
