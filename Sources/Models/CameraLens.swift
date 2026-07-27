import AVFoundation
import Foundation

/// A physical rear lens.
///
/// Only *discrete* physical devices appear here. The virtual multi-lens devices
/// (`.builtInDualCamera`, `.builtInTripleCamera`) are deliberately excluded:
/// they are not usable in an `AVCaptureMultiCamSession`, because the automatic
/// lens switching they perform cannot be scheduled against a second camera.
enum CameraLens: String, CaseIterable, Codable, Sendable, Identifiable {
    case ultraWide
    case wide
    case telephoto

    var id: String { rawValue }

    var deviceType: AVCaptureDevice.DeviceType {
        switch self {
        case .ultraWide: .builtInUltraWideCamera
        case .wide: .builtInWideAngleCamera
        case .telephoto: .builtInTelephotoCamera
        }
    }

    var displayName: String {
        switch self {
        case .ultraWide: String(localized: "Ultra Wide", comment: "Rear lens name")
        case .wide: String(localized: "Wide", comment: "Rear lens name")
        case .telephoto: String(localized: "Telephoto", comment: "Rear lens name")
        }
    }

    /// Label shown when the true zoom multiplier could not be derived from the
    /// hardware's field of view.
    var fallbackShortLabel: String {
        switch self {
        case .ultraWide: "0.5×"
        case .wide: "1×"
        case .telephoto: "3×"
        }
    }

    /// Ordering for the lens picker: widest to longest, matching Apple's Camera.
    var sortOrder: Int {
        switch self {
        case .ultraWide: 0
        case .wide: 1
        case .telephoto: 2
        }
    }

    init?(deviceType: AVCaptureDevice.DeviceType) {
        switch deviceType {
        case .builtInUltraWideCamera: self = .ultraWide
        case .builtInWideAngleCamera: self = .wide
        case .builtInTelephotoCamera: self = .telephoto
        default: return nil
        }
    }
}

/// A rear lens that this device can actually run alongside the front camera,
/// together with the zoom label to show for it.
///
/// The label is derived at discovery time from the lens' field of view relative
/// to the wide camera, so an iPhone with a 5× telephoto shows "5×" and one with
/// a 3× telephoto shows "3×", without hardcoding a device table.
struct LensOption: Equatable, Sendable, Identifiable {
    var lens: CameraLens
    var shortLabel: String

    var id: CameraLens { lens }
}
