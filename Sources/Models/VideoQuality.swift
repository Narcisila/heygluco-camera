import CoreGraphics
import Foundation

/// The capture resolutions the user can ask for.
///
/// This is a *request*, not a promise. `AVCaptureMultiCamSession` only accepts
/// format combinations whose combined hardware cost fits the device, so
/// `MultiCamFormatSelector` treats these as the top of a downgrade ladder and
/// reports back what it actually negotiated.
enum VideoQuality: String, CaseIterable, Codable, Sendable, Identifiable, Comparable {
    case hd720
    case hd1080
    case uhd4K

    var id: String { rawValue }

    /// Long edge of the frame in pixels — the dimension that is invariant under
    /// rotation, which is what format matching should key off.
    var longEdge: Int {
        switch self {
        case .hd720: 1280
        case .hd1080: 1920
        case .uhd4K: 3840
        }
    }

    /// Short edge of the frame in pixels.
    var shortEdge: Int {
        switch self {
        case .hd720: 720
        case .hd1080: 1080
        case .uhd4K: 2160
        }
    }

    var displayName: String {
        switch self {
        case .hd720: "720p"
        case .hd1080: "1080p"
        case .uhd4K: "4K"
        }
    }

    var detailText: String {
        switch self {
        case .hd720: String(localized: "Smallest files, coolest running", comment: "Quality detail")
        case .hd1080: String(localized: "Best balance of quality and heat", comment: "Quality detail")
        case .uhd4K: String(localized: "Maximum detail, if the device allows", comment: "Quality detail")
        }
    }

    /// Target average bit rate for the *merged* output, in bits per second.
    ///
    /// Tuned above Apple's HEVC defaults because the composed frame contains two
    /// independent scenes and a hard PiP edge, both of which cost bits.
    var mergedBitRate: Int {
        switch self {
        case .hd720: 8_000_000
        case .hd1080: 16_000_000
        case .uhd4K: 48_000_000
        }
    }

    /// Target average bit rate for an individual, uncomposed camera stream.
    var streamBitRate: Int {
        switch self {
        case .hd720: 6_000_000
        case .hd1080: 12_000_000
        case .uhd4K: 36_000_000
        }
    }

    /// The next rung down the ladder, or `nil` at the bottom.
    var lowerQuality: VideoQuality? {
        switch self {
        case .uhd4K: .hd1080
        case .hd1080: .hd720
        case .hd720: nil
        }
    }

    /// Every quality from this one down to 720p, highest first.
    var descendingLadder: [VideoQuality] {
        var rungs: [VideoQuality] = [self]
        var current = self
        while let next = current.lowerQuality {
            rungs.append(next)
            current = next
        }
        return rungs
    }

    static func < (lhs: VideoQuality, rhs: VideoQuality) -> Bool {
        lhs.longEdge < rhs.longEdge
    }
}
