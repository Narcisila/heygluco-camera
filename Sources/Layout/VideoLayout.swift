import Foundation

/// How the two camera streams are arranged, both on screen and in the recorded file.
///
/// The same value drives the live preview and the recorded composition, so the
/// naming here is deliberately unambiguous — see the diagrams on each case.
enum VideoLayout: String, CaseIterable, Codable, Sendable, Identifiable {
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

    /// Two equal halves stacked one above the other — the streams are arranged
    /// *vertically*, separated by a horizontal divider.
    ///
    /// ```
    /// ┌───────────────┐
    /// │   PRIMARY     │
    /// ├───────────────┤
    /// │  SECONDARY    │
    /// └───────────────┘
    /// ```
    case verticalSplit

    /// Two equal halves side by side — the streams are arranged *horizontally*,
    /// separated by a vertical divider.
    ///
    /// ```
    /// ┌───────┬───────┐
    /// │PRIMARY│SECOND.│
    /// └───────┴───────┘
    /// ```
    case horizontalSplit

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .frontFullscreen: String(localized: "Front Full", comment: "Layout name")
        case .rearFullscreen: String(localized: "Rear Full", comment: "Layout name")
        case .verticalSplit: String(localized: "Vertical Split", comment: "Layout name")
        case .horizontalSplit: String(localized: "Horizontal Split", comment: "Layout name")
        }
    }

    var symbolName: String {
        switch self {
        case .frontFullscreen: "person.crop.rectangle"
        case .rearFullscreen: "camera.viewfinder"
        case .verticalSplit: "rectangle.split.1x2"
        case .horizontalSplit: "rectangle.split.2x1"
        }
    }

    /// `true` when the layout renders one stream as a floating, draggable window.
    var usesPictureInPicture: Bool {
        switch self {
        case .frontFullscreen, .rearFullscreen: true
        case .verticalSplit, .horizontalSplit: false
        }
    }

    /// The camera that occupies the full frame, for picture-in-picture layouts.
    ///
    /// `nil` for split layouts, where the primary camera is chosen separately so
    /// the user can swap the halves without leaving the layout.
    var fullscreenSource: CameraSource? {
        switch self {
        case .frontFullscreen: .front
        case .rearFullscreen: .rear
        case .verticalSplit, .horizontalSplit: nil
        }
    }

    /// Exchanges the two streams' roles without changing the arrangement.
    ///
    /// For picture-in-picture layouts this flips which camera is fullscreen; for
    /// split layouts the arrangement is symmetric, so the caller flips
    /// ``LayoutConfiguration/splitPrimary`` instead and the layout is unchanged.
    var swappingSources: VideoLayout {
        switch self {
        case .frontFullscreen: .rearFullscreen
        case .rearFullscreen: .frontFullscreen
        case .verticalSplit: .verticalSplit
        case .horizontalSplit: .horizontalSplit
        }
    }
}
