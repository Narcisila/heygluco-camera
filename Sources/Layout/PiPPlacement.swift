import CoreGraphics
import Foundation

/// The three sizes the picture-in-picture window cycles through.
///
/// The fraction applies to the container's **long edge**. Because the window
/// keeps the container's aspect ratio, that single fraction also happens to be
/// the window's size in normalized container coordinates on *both* axes — see
/// ``LayoutSolver`` for why.
enum PiPSize: String, CaseIterable, Codable, Sendable, Identifiable {
    case small
    case medium
    case large

    var id: String { rawValue }

    /// Window long edge as a fraction of the container's long edge.
    var fractionOfLongEdge: CGFloat {
        switch self {
        case .small: 0.22
        case .medium: 0.30
        case .large: 0.38
        }
    }

    var displayName: String {
        switch self {
        case .small: String(localized: "Small", comment: "PiP window size")
        case .medium: String(localized: "Medium", comment: "PiP window size")
        case .large: String(localized: "Large", comment: "PiP window size")
        }
    }

    /// Cycles small → medium → large → small, for the single-tap resize gesture.
    var next: PiPSize {
        switch self {
        case .small: .medium
        case .medium: .large
        case .large: .small
        }
    }
}

/// Where the picture-in-picture window sits and how big it is.
///
/// The centre is stored in normalized container coordinates with a **top-left
/// origin**, matching UIKit/SwiftUI. It is stored unclamped and clamped lazily
/// at solve time, so a position that is legal in portrait survives a trip
/// through landscape and back instead of being permanently squashed.
struct PiPPlacement: Equatable, Codable, Sendable {
    var size: PiPSize
    var normalizedCenter: CGPoint

    init(size: PiPSize = .medium, normalizedCenter: CGPoint = Self.defaultCenter) {
        self.size = size
        self.normalizedCenter = normalizedCenter
    }

    /// Top-trailing by default — it keeps the window clear of the recording
    /// controls, which live along the bottom edge.
    static let defaultCenter = CGPoint(x: 0.76, y: 0.17)

    static let `default` = PiPPlacement()
}
