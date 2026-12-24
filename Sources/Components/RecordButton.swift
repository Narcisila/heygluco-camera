import SwiftUI

/// The primary record control.
///
/// Follows the shape language of Apple's Camera app — a white ring with a red
/// fill that morphs from a circle to a rounded square while recording — because
/// it is the one control users already know without being taught. The ring is
/// deliberately larger than the HIG minimum: it is pressed one-handed, often
/// without looking.
struct RecordButton: View {

    var isRecording: Bool
    var isEnabled: Bool
    var action: () -> Void

    @State private var isPressed = false

    private var innerSize: CGFloat {
        isRecording ? Theme.recordButtonSize * 0.40 : Theme.recordButtonSize * 0.80
    }

    private var innerCornerRadius: CGFloat {
        isRecording ? Theme.recordButtonSize * 0.10 : Theme.recordButtonSize * 0.40
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .strokeBorder(Theme.cream, lineWidth: 4)
                    .frame(width: Theme.recordButtonSize, height: Theme.recordButtonSize)

                RoundedRectangle(cornerRadius: innerCornerRadius, style: .continuous)
                    .fill(Theme.recordRed)
                    .frame(width: innerSize, height: innerSize)
            }
            .scaleEffect(isPressed ? 0.92 : 1)
            .opacity(isEnabled ? 1 : 0.4)
            .animation(Theme.interactive, value: isRecording)
            .animation(Theme.interactive, value: isPressed)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in isPressed = true }
                .onEnded { _ in isPressed = false }
        )
        .accessibilityLabel(isRecording ? "Stop recording" : "Start recording")
        .accessibilityIdentifier("recordButton")
        .accessibilityAddTraits(.isButton)
    }
}

#Preview {
    HStack(spacing: 40) {
        RecordButton(isRecording: false, isEnabled: true) {}
        RecordButton(isRecording: true, isEnabled: true) {}
        RecordButton(isRecording: false, isEnabled: false) {}
    }
    .padding(40)
    .background(Color.black)
}
