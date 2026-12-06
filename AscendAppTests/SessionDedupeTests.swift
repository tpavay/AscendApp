import Foundation
import Testing
@testable import AscendApp

/// The same-session rule on the device, held to the vector the server's derivation reads.
struct SessionDedupeTests {
    private struct Vector: Decodable {
        let cases: [Case]
        let bulk: Bulk

        struct Case: Decodable {
            let name: String
            let sessions: [Entry]
            let duplicates: [String]
        }

        struct Entry: Decodable {
            let id: String
            let source: String
            let startSeconds: Double
            let durationSeconds: Double
            let steps: Int
        }

        struct Bulk: Decodable {
            let sessions: Int
            let spacingSeconds: Double
            let durationSeconds: Double
            let steps: Int
            let twinOffsetSeconds: Double
        }
    }

    private static let base = Date(timeIntervalSince1970: 1_788_220_800)

    private static func vector() throws -> Vector {
        let url = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "SharedTestVectors/session-dedupe-vector.json")
        return try JSONDecoder().decode(Vector.self, from: Data(contentsOf: url))
    }

    /// A source the rule ignores never becomes a session.
    private static func session(_ entry: Vector.Entry) throws -> SessionDedupe.Session? {
        let source = try #require(WorkoutSource(rawValue: entry.source))
        return SessionDedupe.Kind(source: source).map {
            SessionDedupe.Session(
                id: entry.id,
                kind: $0,
                start: base.addingTimeInterval(entry.startSeconds),
                duration: entry.durationSeconds,
                steps: entry.steps
            )
        }
    }

    @Test
    func everySharedVectorCaseGetsTheSameAnswerOnTheDevice() throws {
        let vector = try Self.vector()
        #expect(vector.cases.count >= 20)

        for testCase in vector.cases {
            let sessions = try testCase.sessions.compactMap(Self.session)

            #expect(SessionDedupe.duplicates(in: sessions) == Set(testCase.duplicates), "\(testCase.name)")
            #expect(
                SessionDedupe.duplicates(in: sessions.reversed()) == Set(testCase.duplicates),
                "\(testCase.name): order changes nothing"
            )
        }
    }

    @Test
    func aClimbAlreadyStoredAlwaysStands() {
        func session(_ id: String, _ kind: SessionDedupe.Kind, _ steps: Int) -> SessionDedupe.Session {
            .init(id: id, kind: kind, start: Self.base, duration: 1_800, steps: steps)
        }

        let repeats = SessionDedupe.duplicates(
            among: [session("incoming", .imported, 3_000)],
            alreadyHeld: [session("typed", .typed, 3_100)]
        )

        #expect(repeats == ["incoming"], "an import never displaces a climb the climber already has")
    }

    @Test
    func aBulkHistoryOfTwinsKeepsOneOfEach() throws {
        let bulk = try Self.vector().bulk
        let sessions = (0..<bulk.sessions).flatMap { index in
            [("a", 0), ("b", bulk.twinOffsetSeconds)].map { suffix, offset in
                SessionDedupe.Session(
                    id: String(format: "%05d-%@", index, suffix),
                    kind: .imported,
                    start: Self.base.addingTimeInterval(Double(index) * bulk.spacingSeconds + offset),
                    duration: bulk.durationSeconds,
                    steps: bulk.steps
                )
            }
        }

        var losers = Set<String>()
        let spent = ContinuousClock().measure { losers = SessionDedupe.duplicates(in: sessions) }

        #expect(losers.count == bulk.sessions)
        // A pairwise comparison of 2,000 records takes seconds in an unoptimised build.
        #expect(spent < .seconds(1), "\(spent)")
    }
}
