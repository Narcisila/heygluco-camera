import SwiftUI

/// Shown when the hardware cannot run two cameras at once.
///
/// The honest answer is short: MultiCam needs an iPhone XS or later, and the
/// Simulator cannot do it at all. Saying so plainly beats a spinner that never
/// resolves.
struct UnsupportedDeviceView: View {
    var body: some View {
        MessageScreen(
            symbolName: "video.slash",
            title: String(localized: "Dual camera not available", comment: "Unsupported device"),
            message: String(
                localized: "This device can’t run the front and rear cameras at the same time. HeyGluco Camera needs an iPhone XS or later — and the Simulator can’t do it at all.",
                comment: "Unsupported device detail"
            )
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("unsupportedDevice")
    }
}

/// Shown when the capture session failed and the user can retry.
struct CaptureFailureView: View {
    let error: CaptureError
    var onRetry: () -> Void

    var body: some View {
        MessageScreen(
            symbolName: "exclamationmark.triangle",
            title: error.errorDescription ?? String(localized: "Camera unavailable", comment: "Capture failure"),
            message: error.recoverySuggestion
        ) {
            Button("Try Again", action: onRetry)
                .buttonStyle(ProminentActionButtonStyle())
                .accessibilityIdentifier("captureFailure.retry")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("captureFailure")
    }
}

/// A centred icon, headline and explanation, with an optional action.
struct MessageScreen<Action: View>: View {

    let symbolName: String
    let title: String
    var message: String?
    @ViewBuilder var action: () -> Action

    init(
        symbolName: String,
        title: String,
        message: String? = nil,
        @ViewBuilder action: @escaping () -> Action = { EmptyView() }
    ) {
        self.symbolName = symbolName
        self.title = title
        self.message = message
        self.action = action
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 20) {
                Image(systemName: symbolName)
                    .font(.system(size: 52, weight: .light))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white)
                    .accessibilityHidden(true)

                Text(title)
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)

                if let message {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.68))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                action()
                    .padding(.top, 8)
            }
            .padding(.horizontal, 36)
            .frame(maxWidth: 460)
        }
    }
}

#Preview("Unsupported") {
    UnsupportedDeviceView()
}

#Preview("Failure") {
    CaptureFailureView(error: .hardwareCostExceeded(1.4)) {}
}
