import Foundation

/// Failures that stop the capture graph from running.
///
/// Every case carries a user-facing recovery suggestion, because on a MultiCam
/// session "it did not start" has half a dozen genuinely different causes and a
/// generic alert would leave the user with nothing to try.
enum CaptureError: Error, Equatable, Sendable, LocalizedError {
    /// The device (or the Simulator) has no `AVCaptureMultiCamSession` support.
    case multiCamUnsupported
    /// A required camera could not be found.
    case cameraUnavailable(CameraSource)
    /// The chosen front/rear pair is not a combination this device can run together.
    case unsupportedDeviceCombination
    /// No format satisfying even the lowest rung of the ladder was found.
    case noCompatibleFormat
    /// The combined hardware cost stayed above 1.0 after every downgrade.
    case hardwareCostExceeded(Float)
    /// `AVCaptureSession` refused an input or output.
    case configurationFailed(String)
    /// The audio session could not be put into recording mode.
    case audioSessionFailed(String)
    /// A runtime error arrived after the session had started.
    case runtimeError(String)

    var errorDescription: String? {
        switch self {
        case .multiCamUnsupported:
            String(localized: "This device can’t run two cameras at once.", comment: "Error")
        case .cameraUnavailable(let source):
            String(localized: "The \(source.displayName.lowercased()) camera isn’t available.", comment: "Error")
        case .unsupportedDeviceCombination:
            String(localized: "This pair of cameras can’t run at the same time.", comment: "Error")
        case .noCompatibleFormat:
            String(localized: "No dual-camera video format is available.", comment: "Error")
        case .hardwareCostExceeded:
            String(localized: "This combination is too demanding for the device.", comment: "Error")
        case .configurationFailed:
            String(localized: "The camera couldn’t be set up.", comment: "Error")
        case .audioSessionFailed:
            String(localized: "Audio couldn’t be set up.", comment: "Error")
        case .runtimeError:
            String(localized: "The camera stopped unexpectedly.", comment: "Error")
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .multiCamUnsupported:
            String(localized: "Dual camera recording needs an iPhone XS or later. The Simulator can’t do it at all.", comment: "Recovery")
        case .cameraUnavailable:
            String(localized: "Close any other app that might be using the camera, then try again.", comment: "Recovery")
        case .unsupportedDeviceCombination:
            String(localized: "Pick a different rear lens.", comment: "Recovery")
        case .noCompatibleFormat:
            String(localized: "Try a lower resolution in Settings.", comment: "Recovery")
        case .hardwareCostExceeded:
            String(localized: "Lower the resolution or frame rate in Settings.", comment: "Recovery")
        case .configurationFailed(let detail), .audioSessionFailed(let detail), .runtimeError(let detail):
            detail
        }
    }
}

/// Failures specific to writing files, separated from capture so the UI can keep
/// the preview alive when only the recording failed.
enum RecordingError: Error, Equatable, Sendable, LocalizedError {
    case notEnoughStorage(requiredBytes: Int64, availableBytes: Int64)
    case writerSetupFailed(String)
    case writerFailed(String)
    case noFramesCaptured
    case photoLibraryDenied
    case photoLibrarySaveFailed(String)
    case alreadyRecording

    var errorDescription: String? {
        switch self {
        case .notEnoughStorage:
            String(localized: "Not enough storage to record.", comment: "Error")
        case .writerSetupFailed:
            String(localized: "The recording couldn’t be started.", comment: "Error")
        case .writerFailed:
            String(localized: "The recording stopped because of a write error.", comment: "Error")
        case .noFramesCaptured:
            String(localized: "No video was captured.", comment: "Error")
        case .photoLibraryDenied:
            String(localized: "HeyGluco Camera can’t save to Photos.", comment: "Error")
        case .photoLibrarySaveFailed:
            String(localized: "The recording couldn’t be saved to Photos.", comment: "Error")
        case .alreadyRecording:
            String(localized: "A recording is already in progress.", comment: "Error")
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .notEnoughStorage(_, let available):
            String(
                localized: "Only \(Formatters.storage(available)) is free. Free up some space and try again.",
                comment: "Recovery"
            )
        case .photoLibraryDenied:
            String(localized: "Allow “Add Photos Only” access in Settings › Privacy › Photos. Your recordings are still on disk in the meantime.", comment: "Recovery")
        case .writerSetupFailed(let detail), .writerFailed(let detail), .photoLibrarySaveFailed(let detail):
            detail
        case .noFramesCaptured:
            String(localized: "Hold the recording for at least a moment before stopping.", comment: "Recovery")
        case .alreadyRecording:
            nil
        }
    }
}
