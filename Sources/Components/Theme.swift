import SwiftUI

/// Visual constants for the camera UI.
///
/// A camera app lives on top of moving video, so the usual system materials are
/// not enough on their own — controls need their own consistent scrim, corner
/// radius and hit area to stay legible over a bright sky or a dark room.
enum Theme {

    // MARK: Colour

    /// The recording red. Matches the system red so it reads as "recording"
    /// rather than "error".
    static let recordRed = Color(red: 1.0, green: 0.231, blue: 0.188)

    /// Controls sit on this when a material is too subtle.
    static let controlScrim = Color.black.opacity(0.35)

    /// Text and glyphs over live video.
    static let onVideo = Color.white

    static let onVideoSecondary = Color.white.opacity(0.72)

    // MARK: Metrics

    /// Minimum tap target. 44pt is the HIG floor; the primary controls are
    /// deliberately larger because they are used one-handed while filming.
    static let minimumHitTarget: CGFloat = 44

    static let controlSize: CGFloat = 52
    static let recordButtonSize: CGFloat = 78
    static let cornerRadius: CGFloat = 18
    static let compactCornerRadius: CGFloat = 12
    static let screenMargin: CGFloat = 20
    static let controlSpacing: CGFloat = 14

    // MARK: Motion

    /// Used for anything the user directly manipulates — snappy, no overshoot
    /// that would feel like lag.
    static let interactive = Animation.spring(response: 0.32, dampingFraction: 0.82)

    /// Layout changes and appearance transitions.
    static let transition = Animation.smooth(duration: 0.28)

    /// The pulse on the recording indicator.
    static let pulse = Animation.easeInOut(duration: 0.85).repeatForever(autoreverses: true)
}

/// A circular, glassy control button sized for use while filming.
struct CameraControlButtonStyle: ButtonStyle {
    var size: CGFloat = Theme.controlSize
    var isActive: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size * 0.4, weight: .medium))
            .foregroundStyle(isActive ? Color.black : Theme.onVideo)
            .frame(width: size, height: size)
            .background {
                Circle()
                    .fill(isActive ? AnyShapeStyle(Color.white) : AnyShapeStyle(.ultraThinMaterial))
            }
            .overlay {
                Circle().strokeBorder(Color.white.opacity(isActive ? 0 : 0.14), lineWidth: 0.5)
            }
            .scaleEffect(configuration.isPressed ? 0.90 : 1)
            .animation(Theme.interactive, value: configuration.isPressed)
            .animation(Theme.interactive, value: isActive)
            .contentShape(Circle())
    }
}

/// A wide, prominent button for the permission and error screens.
struct ProminentActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Color.black)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(Theme.interactive, value: configuration.isPressed)
    }
}

extension View {
    /// Applies the standard pill background used behind HUD readouts.
    func hudCapsule() -> some View {
        self
            .font(.system(.footnote, design: .rounded, weight: .semibold))
            .foregroundStyle(Theme.onVideo)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay { Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5) }
    }
}
