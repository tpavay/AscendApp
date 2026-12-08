import Foundation

/// How a floor count is written to Firestore.
///
/// A whole count is written as an integer, exactly as every build before decimal floors wrote it,
/// so a climb with whole floors is the same document it always was and an older build reads it
/// unchanged. Only a count that is not whole is written as a decimal; an older build reading one
/// takes its whole part and keeps the climb (its parser falls back to `NSNumber.intValue`).
enum FirestoreFloors {
    static func value(_ floors: Double) -> Any {
        if floors.isFinite, floors.rounded() == floors, abs(floors) < Double(Int32.max) {
            return Int(floors)
        }
        return floors
    }

    /// A stored floor count: a whole number from every build before decimal floors, a decimal
    /// after. Nil for a value no climb can hold - negative, not a finite number, or not a number.
    static func parse(_ value: Any?) -> Double? {
        let number: Double? = switch value {
        case let value as Int: Double(value)
        case let value as Int64: Double(value)
        case let value as Double: value
        case let value as NSNumber: value.doubleValue
        default: nil
        }
        guard let number, number.isFinite, number >= 0 else { return nil }
        return number
    }
}
