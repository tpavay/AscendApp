import Foundation

/// How Ascend turns a step count into floors climbed, and how it writes a floor count down.
///
/// One definition for every surface: the `floors` a saved workout stores - which the weekly
/// recap and the leaderboard totals sum - and the figure drawn while that climb is still
/// running. A live screen that counted floors its own way would disagree with the workout it
/// becomes the moment the climb is saved.
///
/// Floors are not whole. A climber who stops eight steps into a floor climbed half of it, so the
/// count is the exact quotient of steps and the conversion rate, never rounded to a whole floor.
/// Rows saved before that change hold whole floors, and they stay exactly as they were stored.
///
/// It lives in this folder because the widget extension compiles these files and not
/// `Workout`, so the Lock Screen reads the same rule the app does.
enum FloorsClimbed {
    static let stepsPerFloor = 16

    /// The most decimal places a floor count is shown or typed with.
    static let fractionDigits = 1

    /// Floors for a step count, exactly: 200 steps is 12.5 floors.
    static func count(forSteps steps: Int, stepsPerFloor: Int = stepsPerFloor) -> Double {
        guard stepsPerFloor > 0 else { return 0 }
        return Double(steps) / Double(stepsPerFloor)
    }

    /// Steps for a floor count, to the nearest whole step - steps are always whole, floors are not.
    static func steps(forFloors floors: Double, stepsPerFloor: Int = stepsPerFloor) -> Int {
        guard floors.isFinite, floors > 0, stepsPerFloor > 0 else { return 0 }
        return Int((floors * Double(stepsPerFloor)).rounded())
    }

    /// Whether a stored floor count is the one its steps convert to - exactly, or rounded to the
    /// whole floor every build before decimal floors stored. False for a count a climber typed or
    /// edited.
    static func isDerived(floors: Double, fromSteps steps: Int, stepsPerFloor: Int = stepsPerFloor) -> Bool {
        let exact = count(forSteps: steps, stepsPerFloor: stepsPerFloor)
        return floors == exact || floors == exact.rounded()
    }

    /// The widest count a climb toward `floors` can draw, for sizing a field before the climb
    /// fills it: the whole part with a decimal on, since a count partway up a floor carries one.
    static func widestFormatted(upTo floors: Double) -> String {
        let whole = max(floors, 0).rounded(.down)
        return formatted(fractionDigits > 0 ? whole + 0.5 : whole)
    }

    /// A floor count as Ascend writes it: `77` when whole, `12.5` when not, grouped and with the
    /// decimal separator of the reader's locale. Rounded to tenths first, so 76.97 reads `77`
    /// rather than `77.0`.
    static func formatted(_ floors: Double, locale: Locale = .autoupdatingCurrent) -> String {
        floors.formatted(
            .number
                .precision(.fractionLength(0...fractionDigits))
                .locale(locale)
        )
    }

    /// The count with its noun, for a line that states floors in running text: `77 floors`,
    /// `1 floor`, `12.5 floors`. Only a count that reads exactly one takes the singular.
    static func phrase(_ floors: Double, locale: Locale = .autoupdatingCurrent) -> String {
        "\(formatted(floors, locale: locale)) \(noun(for: floors))"
    }

    /// The phrase of the whole floors in `floors`, for sizing a line that has no width to give a
    /// decimal: the line takes the room its whole count would and draws the decimal inside it.
    static func wholePhrase(_ floors: Double, locale: Locale = .autoupdatingCurrent) -> String {
        "\(formatted(max(floors, 0).rounded(.down), locale: locale)) floors"
    }

    static func phrase(forSteps steps: Int) -> String {
        phrase(count(forSteps: steps))
    }

    /// `floor` for a count that reads one, `floors` for everything else, 0.5 and 1.5 included.
    static func noun(for floors: Double) -> String {
        roundedForDisplay(floors) == 1 ? "floor" : "floors"
    }

    /// The value a reader sees, so a comparison agrees with what `formatted` draws.
    static func roundedForDisplay(_ floors: Double) -> Double {
        let scale = pow(10, Double(fractionDigits))
        return (floors * scale).rounded() / scale
    }
}
