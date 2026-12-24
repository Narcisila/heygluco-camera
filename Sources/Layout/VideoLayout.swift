import Foundation

/// How the two camera streams are arranged, both on screen and in the recorded file.
///
/// The same value drives the live preview and the recorded composition, so the
/// naming here is deliberately unambiguous — see the diagrams on each case.
enum VideoLayout: String, CaseIterable, Codable, Sendable, Identifiable {
    case solo

    /// Front camera fills the frame, rear camera sits in the picture-in-picture window.
    ///
    /// ```
    /// ┌───────────────┐
    /// │ FRONT   ┌───┐ │
    /// │         │REAR│ │
    /// │         └───┘ │
    /// └───────────────┘
    /// ```
    case frontFullscreen

    /// Rear camera fills the frame, front camera sits in the picture-in-picture window.
    ///
    /// ```
    /// ┌───────────────┐
    /// │ REAR   ┌────┐ │
    /// │        │FRNT│ │
    /// │        └────┘ │
    /// └───────────────┘
    /// ```
    case rearFullscreen

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .solo: String(localized: "Solo", comment: "One visible camera")
        case .frontFullscreen: String(localized: "Front + PiP", comment: "Layout name")
        case .rearFullscreen: String(localized: "Rear + PiP", comment: "Layout name")
        }
    }

    var symbolName: String {
        switch self {
        case .solo: "rectangle.inset.filled"
        case .frontFullscreen: "person.crop.rectangle"
        case .rearFullscreen: "camera.viewfinder"
        }
    }

    /// `true` when the layout renders one stream as a floating, draggable window.
    var usesPictureInPicture: Bool {
        switch self {
        case .frontFullscreen, .rearFullscreen: true
        case .solo: false
        }
    }

    /// The camera that occupies the full frame, for picture-in-picture layouts.
    ///
    /// Solo stores its active camera in LayoutConfiguration.
    var fullscreenSource: CameraSource? {
        switch self {
        case .frontFullscreen: .front
        case .rearFullscreen: .rear
        case .solo: nil
        }
    }

    /// Exchanges the two streams' roles without changing the arrangement.
    ///
    var swappingSources: VideoLayout {
        switch self {
        case .solo: .solo
        case .frontFullscreen: .rearFullscreen
        case .rearFullscreen: .frontFullscreen
        }
    }
}
