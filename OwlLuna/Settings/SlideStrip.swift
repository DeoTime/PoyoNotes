import SwiftUI

/// A Settings strip that slides freely either way from a middle: the title and what is chosen, a word at each end, and a
/// square knob. `value` runs from -1 at the low end through 0, the one mark, to 1 at the high end.
struct SlideStrip: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let readout: String
    let low: LocalizedStringKey
    let high: LocalizedStringKey
    let identifier: String
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        StripLayout(title: title, readout: readout, low: low, high: high) {
            SlideTrack(value: $value, label: Text(title), readout: Text(readout), identifier: identifier, flipped: direction == .rightToLeft)
        }
    }
}

/// The well the knob slides in, a mustard mark at its middle. The knob stays where it is left, but takes hold of the middle when it is let go close by.
private struct SlideTrack: View {
    @Binding var value: Double
    let label: Text
    let readout: Text
    let identifier: String
    let flipped: Bool
    /// Where the knob's middle is while it is slid, and how far from it the touch took hold.
    @State private var slide: (x: CGFloat, grip: CGFloat)?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Values this near the middle are the middle.
    private static let hold = 0.04
    /// How far an arrow key or VoiceOver's swipe goes.
    private static let step = 0.05

    var body: some View {
        GeometryReader { proxy in
            let travel = max(proxy.size.width - StripKnob.width, 1), middle = proxy.size.height / 2
            let mark = x(of: 0, travel: travel), knob = x(of: value, travel: travel)
            ZStack {
                Color.clear
                    .well(in: RoundedRectangle.thumb)
                    .frame(height: 16)
                Rectangle()
                    .fill(Color.mustard)
                    .overlay { if contrast == .increased { Rectangle().strokeBorder(plateEdge(contrast), lineWidth: 0.5) } }
                    .frame(width: 3, height: 20)
                    .position(x: mark, y: middle)
                StripKnob()
                    .position(x: slide?.x ?? knob, y: middle)
                    .animation(slide == nil && !reduceMotion ? Motion.quick : nil, value: value)
            }
            .contentShape(Rectangle())
            .gesture(StripHold { location, phase in
                switch phase {
                case .tap:
                    choose(at: location.x, travel: travel)
                case .began:
                    slide = (knob, abs(location.x - knob) <= 22 ? location.x - knob : 0)
                    fallthrough
                case .moved:
                    guard let held = slide else { return }
                    let moved = within(location.x - held.grip, StripKnob.width / 2, StripKnob.width / 2 + travel)
                    slide = (moved, held.grip)
                    choose(at: moved, travel: travel)
                case .ended:
                    withAnimation(reduceMotion ? nil : Motion.quick) { slide = nil }
                }
            })
            .focusable()
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                switch press.key {
                case .leftArrow: step(flipped ? 1 : -1)
                case .rightArrow: step(flipped ? -1 : 1)
                case .upArrow: step(1)
                default: step(-1)
                }
                return .handled
            }
            // A tick at the middle and at either end, not all the way along.
            .sensoryFeedback(trigger: value) { (_: Double, now: Double) -> SensoryFeedback? in
                now == 0 || abs(now) == 1 ? .selection : nil
            }
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(readout)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(1)
                case .decrement: step(-1)
                @unknown default: break
                }
            }
            // A tap from Voice Control or VoiceOver lands on the knob, which leaves the value as it is.
            .accessibilityActivationPoint(UnitPoint(x: knob / max(proxy.size.width, 1), y: 0.5))
            .accessibilityIdentifier(identifier)
        }
        .frame(height: 44)
        .environment(\.layoutDirection, .leftToRight)
    }

    // Each of these is worked out in short typed steps, which the compiler checks quickly.

    private func within(_ x: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        min(max(x, low), high)
    }

    private func along(_ place: CGFloat) -> CGFloat {
        flipped ? 1 - place : place
    }

    /// Where the knob's middle is at `value`.
    private func x(of value: Double, travel: CGFloat) -> CGFloat {
        let place: CGFloat = (CGFloat(value) + 1) / 2
        return StripKnob.width / 2 + travel * along(place)
    }

    private func choose(at x: CGFloat, travel: CGFloat) {
        let start: CGFloat = StripKnob.width / 2
        let place: CGFloat = along(within((x - start) / travel, 0, 1))
        let wanted: Double = Double(place) * 2 - 1
        choose(abs(wanted) < Self.hold ? 0 : wanted)
    }

    private func step(_ by: Double) {
        let steps: Double = (value / Self.step).rounded() + by
        choose(steps * Self.step)
    }

    /// In whole hundredths, so that a slide sets nothing between two readings.
    private func choose(_ wanted: Double) {
        let hundredths: Double = (wanted * 100).rounded()
        let new: Double = min(max(hundredths / 100, -1), 1)
        if new != value { value = new }
    }
}
