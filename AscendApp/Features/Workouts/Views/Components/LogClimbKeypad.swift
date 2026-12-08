import SwiftUI

/// The twelve-key pad under the Log a climb fields. Digits and backspace, plus a decimal point
/// while floors are being typed: a climber can stop partway up a floor, but a step count and a
/// console time are always whole, so for those the key stays blank.
struct LogClimbKeypad: View {
    let onDigit: (Int) -> Void
    let onDelete: () -> Void
    /// Called by the decimal key. Nil hides the key, for a number that is always whole.
    var onDecimalSeparator: (() -> Void)?
    /// What the decimal key draws: the climber's own separator, `.` or `,`.
    var decimalSeparator: String = Locale.autoupdatingCurrent.decimalSeparator ?? "."

    private var rows: [[Key]] {
        [
            [.digit(1), .digit(2), .digit(3)],
            [.digit(4), .digit(5), .digit(6)],
            [.digit(7), .digit(8), .digit(9)],
            [onDecimalSeparator == nil ? .blank : .decimalSeparator, .digit(0), .delete]
        ]
    }

    private enum Key: Hashable {
        case digit(Int)
        case decimalSeparator
        case delete
        case blank
    }

    var body: some View {
        let rows = rows
        VStack(spacing: 6) {
            ForEach(rows.indices, id: \.self) { rowIndex in
                HStack(spacing: 6) {
                    ForEach(rows[rowIndex].indices, id: \.self) { columnIndex in
                        key(rows[rowIndex][columnIndex])
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func key(_ key: Key) -> some View {
        switch key {
        case .digit(let digit):
            Button {
                HapticsManager.shared.trigger(.selection)
                onDigit(digit)
            } label: {
                Text("\(digit)")
                    .font(.montserratBold(size: 24))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(keyBackground)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(digit)")

        case .decimalSeparator:
            Button {
                HapticsManager.shared.trigger(.selection)
                onDecimalSeparator?()
            } label: {
                Text(decimalSeparator)
                    .font(.montserratBold(size: 24))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(keyBackground)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Decimal point")
            .accessibilityIdentifier("logClimbKeypad.decimalSeparator")

        case .delete:
            Button {
                HapticsManager.shared.trigger(.selection)
                onDelete()
            } label: {
                Image(systemName: "delete.left")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(keyBackground)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delete")

        case .blank:
            keyBackground
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .accessibilityHidden(true)
        }
    }

    private var keyBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.white.opacity(0.07))
    }
}

#Preview {
    LogClimbKeypad(onDigit: { _ in }, onDelete: {})
        .padding()
        .background(Color.black)
}

#Preview("Floors") {
    LogClimbKeypad(onDigit: { _ in }, onDelete: {}, onDecimalSeparator: {})
        .padding()
        .background(Color.black)
}
