import SwiftUI

/// A transient banner for outcomes and warnings.
///
/// Used instead of alerts throughout: an alert would steal focus mid-shot and
/// force a dismissal for something the user can usually ignore. Anything the
/// user genuinely has to act on — denied permissions — gets a full screen, not
/// a banner.
struct ToastBanner: View {

    let message: ToastMessage
    var onDismiss: () -> Void

    private var tint: Color {
        switch message.kind {
        case .info: .white
        case .success: Theme.teal
        case .warning: .orange
        case .failure: Theme.recordRed
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: message.symbolName)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tint)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(message.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.onVideo)

                if let detail = message.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Theme.onVideoSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                .strokeBorder(tint.opacity(0.28), lineWidth: 0.75)
        }
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        .contentShape(Rectangle())
        .onTapGesture(perform: onDismiss)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("toast")
        .accessibilityAddTraits(.isStaticText)
    }
}

#Preview {
    VStack(spacing: 16) {
        ToastBanner(
            message: ToastMessage(
                kind: .success,
                title: "Saved to Photos",
                detail: "00:42 · 186 MB"
            )
        ) {}
        ToastBanner(
            message: ToastMessage(
                kind: .failure,
                title: "Not enough storage to record.",
                detail: "Only 180 MB is free. Free up some space and try again."
            )
        ) {}
    }
    .padding()
    .background(Color.black)
}
