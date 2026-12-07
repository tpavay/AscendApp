import SwiftUI

/// A number that counts up to its value once, over about a second, when its page appears.
/// Under Reduce Motion it simply shows the value.
///
/// The widest value the count passes through lays out invisibly underneath, so the count
/// never shifts what is around it as digits are added.
struct RecapCountUpText: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let value: Double
    let font: Font
    /// Decimal places shown when the value is not whole. Floors are the one recap figure that is
    /// not always a whole number.
    var fractionDigits = 0
    var alignment: Alignment = .leading
    var delay: TimeInterval = 0
    /// Starts at the final value - for evidence renders, which capture a still frame.
    var isStatic = false

    @State private var displayed: Double?

    init(
        value: Int,
        font: Font,
        alignment: Alignment = .leading,
        delay: TimeInterval = 0,
        isStatic: Bool = false
    ) {
        self.init(value: Double(value), font: font, alignment: alignment, delay: delay, isStatic: isStatic)
    }

    init(
        value: Double,
        fractionDigits: Int = 0,
        font: Font,
        alignment: Alignment = .leading,
        delay: TimeInterval = 0,
        isStatic: Bool = false
    ) {
        self.value = value
        self.fractionDigits = fractionDigits
        self.font = font
        self.alignment = alignment
        self.delay = delay
        self.isStatic = isStatic
    }

    var body: some View {
        Text(Self.widestFormat(upTo: value, fractionDigits: fractionDigits))
            .font(font)
            .monospacedDigit()
            .hidden()
            .overlay(alignment: alignment) {
                Color.clear
                    .modifier(CountingText(value: displayed ?? (isStatic ? value : 0), fractionDigits: fractionDigits, font: font))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.format(value, fractionDigits: fractionDigits))
            .task(id: value) {
                guard !reduceMotion, !isStatic else {
                    displayed = value
                    return
                }
                displayed = 0
                try? await Task.sleep(for: .seconds(delay))
                withAnimation(.easeOut(duration: 1.0)) {
                    displayed = value
                }
            }
    }

    /// The widest text a count up to `value` draws: a whole final value like 77 passes through
    /// 76.9 on the way, so a decimal count reserves the whole part with every decimal place on.
    static func widestFormat(upTo value: Double, fractionDigits: Int = 0) -> String {
        guard fractionDigits > 0 else { return format(value) }
        let whole = max(value, 0).rounded(.down)
        let widestFraction = 1 - pow(10, -Double(fractionDigits))
        return format(whole + widestFraction, fractionDigits: fractionDigits)
    }

    static func format(_ value: Double, fractionDigits: Int = 0) -> String {
        value.formatted(.number.grouping(.automatic).precision(.fractionLength(0...max(fractionDigits, 0))))
    }
}

/// Re-renders the digits at every animation frame so they count rather than jump.
private struct CountingText: ViewModifier, @preconcurrency Animatable {
    var value: Double
    let fractionDigits: Int
    let font: Font

    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    func body(content: Content) -> some View {
        Text(RecapCountUpText.format(value, fractionDigits: fractionDigits))
            .font(font)
            .monospacedDigit()
            .fixedSize()
    }
}
