import SwiftUI

/// Asks for camera and microphone access, and explains what to do when the user
/// has already said no.
///
/// The two states are genuinely different problems: "not asked yet" is solved by
/// a button that prompts, "denied" can only be solved in Settings. Showing one
/// screen that pretends they are the same is how apps end up with a dead
/// "Allow" button that does nothing.
struct PermissionGateView: View {

    @Environment(PermissionService.self) private var permissions

    @State private var isRequesting = false

    private var isBlocked: Bool {
        permissions.camera == .denied || permissions.microphone == .denied
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 28) {
                Spacer(minLength: 0)

                Image("Gluco").resizable().scaledToFit()
                    .frame(height: 92)
                    .accessibilityHidden(true)

                VStack(spacing: 12) {
                    Text(isBlocked ? "Access Needed" : "HeyGluco Camera")
                        .font(.largeTitle.bold())
                        .foregroundStyle(Theme.cream)

                    Text(explanation)
                        .font(.body)
                        .foregroundStyle(Theme.cream.opacity(0.82))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(spacing: 10) {
                    permissionRow(
                        title: String(localized: "Camera", comment: "Permission name"),
                        systemImage: "camera.fill",
                        status: permissions.camera
                    )
                    permissionRow(
                        title: String(localized: "Microphone", comment: "Permission name"),
                        systemImage: "mic.fill",
                        status: permissions.microphone
                    )
                }
                .padding(.top, 4)

                Spacer(minLength: 0)

                Button(action: primaryAction) {
                    Text(isBlocked ? "Open Settings" : "Continue")
                }
                .buttonStyle(ProminentActionButtonStyle())
                .disabled(isRequesting)
                .accessibilityIdentifier(isBlocked ? "permissions.openSettings" : "permissions.continue")
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 40)
            .frame(maxWidth: 480)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("permissionGate")
    }

    private var explanation: String {
        if isBlocked {
            String(
                localized: "HeyGluco Camera records both cameras at once, with sound. Turn Camera and Microphone back on in Settings to continue.",
                comment: "Shown when permissions were denied"
            )
        } else {
            String(
                localized: "Use both cameras to switch angles in a single video. Enable the microphone to record sound.",
                comment: "Shown before requesting permissions"
            )
        }
    }

    @ViewBuilder
    private func permissionRow(title: String, systemImage: String, status: PermissionStatus) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 22)
            Text(title)
                .font(.subheadline.weight(.medium))
            Spacer()
            statusBadge(for: status)
        }
        .foregroundStyle(Theme.cream)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func statusBadge(for status: PermissionStatus) -> some View {
        switch status {
        case .granted:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Theme.teal)
                .accessibilityLabel("Allowed")
        case .denied:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(Theme.recordRed)
                .accessibilityLabel("Denied")
        case .notDetermined:
            Image(systemName: "circle.dashed")
                .foregroundStyle(.white.opacity(0.4))
                .accessibilityLabel("Not asked yet")
        }
    }

    private func primaryAction() {
        if isBlocked {
            permissions.openSystemSettings()
        } else {
            isRequesting = true
            Task {
                await permissions.requestCaptureEssentials()
                isRequesting = false
            }
        }
    }
}

#Preview("Not determined") {
    PermissionGateView()
        .environment(PermissionService())
}
