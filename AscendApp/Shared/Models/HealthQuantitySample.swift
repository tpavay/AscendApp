import Foundation

/// One raw Health quantity sample, with no HealthKit type in sight.
struct HealthQuantitySample: Hashable, Sendable {
    /// The app or device that wrote it.
    let source: String
    let start: Date
    let end: Date
    let value: Double

    /// How much of this sample falls inside `window`: all of an instant that lands in it, else the
    /// share of the sample's own time that overlaps it.
    func value(within window: DateInterval) -> Double {
        let span = end.timeIntervalSince(start)
        guard span > 0 else { return window.contains(start) ? value : 0 }
        let overlap = min(end, window.end).timeIntervalSince(max(start, window.start))
        return value * max(overlap, 0) / span
    }

    /// The window's total with each identical sample counted once, or nil when Health's own sum
    /// should stand.
    ///
    /// One app writing the same samples twice is something Health sums as it finds it. Identical
    /// means the same source, start, end and value. It is only answered here when a single source
    /// wrote into the window: with several, Health's merge of them cannot be reproduced from raw
    /// samples, and adding them together would be worse than the duplicate.
    static func deduplicatedTotal(of samples: [HealthQuantitySample], within window: DateInterval) -> Double? {
        guard let first = samples.first, samples.allSatisfy({ $0.source == first.source }) else { return nil }
        let unique = Set(samples)
        guard unique.count < samples.count else { return nil }
        return unique.reduce(0) { $0 + $1.value(within: window) }
    }
}
