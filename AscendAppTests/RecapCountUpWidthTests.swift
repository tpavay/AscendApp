import Foundation
import Testing
@testable import AscendApp

/// The recap reserves the space of the widest number its count-up draws, so the digits never
/// spill toward the stat beside them while they count.
struct RecapCountUpWidthTests {
    private static let frames = 400

    private func widestDrawn(countingTo value: Double, fractionDigits: Int) -> Int {
        (0...Self.frames)
            .map { RecapCountUpText.format(value * Double($0) / Double(Self.frames), fractionDigits: fractionDigits).count }
            .max() ?? 0
    }

    @Test(arguments: [77.0, 77.5, 9.0, 10.0, 999.0, 1_000.0, 0.5])
    func aDecimalCountReservesRoomForEveryFrame(value: Double) {
        let reserved = RecapCountUpText.widestFormat(upTo: value, fractionDigits: FloorsClimbed.fractionDigits).count

        #expect(widestDrawn(countingTo: value, fractionDigits: FloorsClimbed.fractionDigits) <= reserved)
    }

    @Test func aWholeFloorCountStillReservesItsDecimal() {
        #expect(
            RecapCountUpText.widestFormat(upTo: 77, fractionDigits: 1).count
                > RecapCountUpText.format(77, fractionDigits: 1).count
        )
    }

    @Test(arguments: [0.0, 77.0, 12_345.0])
    func aWholeNumberStatReservesExactlyItsFinalValue(value: Double) {
        #expect(RecapCountUpText.widestFormat(upTo: value) == RecapCountUpText.format(value))
    }
}
