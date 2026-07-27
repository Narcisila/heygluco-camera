import SwiftUI

/// The tap-to-focus indicator.
///
/// Appears at full size, snaps down to its resting size, then fades — the same
/// gesture vocabulary as the system camera, so it reads as "focused here"
/// without a label.
struct FocusReticle: View {

    @State private var scale: CGFloat = 1.45
    @State private var opacity: Double = 0

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(Color.yellow, lineWidth: 1.5)
            .frame(width: 72, height: 72)
            .overlay {
                // Four tick marks, one per edge.
                ForEach(0..<4, id: \.self) { index in
                    Rectangle()
                        .fill(Color.yellow)
                        .frame(width: 1.5, height: 7)
                        .offset(y: -36)
                        .rotationEffect(.degrees(Double(index) * 90))
                }
            }
            .scaleEffect(scale)
            .opacity(opacity)
            .allowsHitTesting(false)
            .onAppear {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.7)) {
                    scale = 1
                    opacity = 1
                }
                withAnimation(.easeOut(duration: 0.35).delay(0.85)) {
                    opacity = 0
                }
            }
            .accessibilityHidden(true)
    }
}

/// Exposure compensation control.
///
/// Vertical on purpose: it sits beside the frame where a thumb already rests,
/// and up-is-brighter needs no explanation.
struct ExposureSlider: View {

    var value: Float
    var range: ClosedRange<Float>
    var onChange: (Float) -> Void

    private var normalized: Double {
        let span = Double(range.upperBound - range.lowerBound)
        guard span > 0 else { return 0.5 }
        return Double(value - range.lowerBound) / span
    }

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "sun.max.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.yellow)

            GeometryReader { proxy in
                ZStack(alignment: .bottom) {
                    Capsule()
                        .fill(Color.white.opacity(0.22))

                    Capsule()
                        .fill(Color.yellow)
                        .frame(height: max(4, proxy.size.height * normalized))
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            let fraction = 1 - (drag.location.y / proxy.size.height)
                            let clamped = min(max(fraction, 0), 1)
                            let span = range.upperBound - range.lowerBound
                            onChange(range.lowerBound + Float(clamped) * span)
                        }
                )
            }
            .frame(width: 6)

            Text(Formatters.exposureBias(value))
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Theme.onVideo)
        }
        .frame(height: 180)
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement()
        .accessibilityIdentifier("exposureSlider")
        .accessibilityLabel("Exposure compensation")
        .accessibilityValue(Formatters.exposureBias(value))
        .accessibilityAdjustableAction { direction in
            let step: Float = 0.3
            switch direction {
            case .increment: onChange(min(value + step, range.upperBound))
            case .decrement: onChange(max(value - step, range.lowerBound))
            @unknown default: break
            }
        }
    }
}
