import Foundation

/// Which of the two simultaneously-running cameras a stream belongs to.
///
/// `HeyGluco Camera` only ever runs exactly two cameras at once, so this is a
/// closed two-case enum rather than an identifier — it doubles as the key for
/// per-camera settings, placements and recording channels.
enum CameraSource: String, CaseIterable, Codable, Sendable, Identifiable {
    case front
    case rear

    var id: String { rawValue }

    var opposite: CameraSource {
        switch self {
        case .front: .rear
        case .rear: .front
        }
    }

    var displayName: String {
        switch self {
        case .front: String(localized: "Front", comment: "Front camera")
        case .rear: String(localized: "Rear", comment: "Rear camera")
        }
    }

    var symbolName: String {
        switch self {
        case .front: "person.crop.square"
        case .rear: "camera"
        }
    }
}
