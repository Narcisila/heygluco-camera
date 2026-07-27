import CoreGraphics
import Foundation

/// Why the capture session is not currently delivering frames.
enum CaptureInterruption: String, Equatable, Sendable {
    case audioInUseByAnotherClient
    case videoDeviceInUseByAnotherClient
    case videoDeviceNotAvailableInBackground
    case videoDeviceNotAvailableWithMultipleForegroundApps
    case videoDeviceNotAvailableDueToSystemPressure
    case sensitiveContentMitigationActivated
    case unknown

    var message: String {
        switch self {
        case .audioInUseByAnotherClient:
            String(localized: "Another app is using the microphone.", comment: "Interruption")
        case .videoDeviceInUseByAnotherClient:
            String(localized: "Another app is using the camera.", comment: "Interruption")
        case .videoDeviceNotAvailableInBackground:
            String(localized: "The camera pauses while DualCam Studio is in the background.", comment: "Interruption")
        case .videoDeviceNotAvailableWithMultipleForegroundApps:
            String(localized: "Dual camera capture needs the full screen. Close Split View to continue.", comment: "Interruption")
        case .videoDeviceNotAvailableDueToSystemPressure:
            String(localized: "The camera paused because the device got too warm.", comment: "Interruption")
        case .sensitiveContentMitigationActivated:
            String(localized: "The camera was paused by Sensitive Content Warning.", comment: "Interruption")
        case .unknown:
            String(localized: "The camera was interrupted.", comment: "Interruption")
        }
    }
}

/// Lifecycle of the capture session itself, independent of recording.
enum SessionPhase: Equatable, Sendable {
    /// Nothing has been configured yet.
    case idle
    /// Devices are being discovered and the graph wired up.
    case configuring
    /// Frames are flowing.
    case running
    /// Temporarily suspended — a phone call, backgrounding, thermal pressure.
    case interrupted(CaptureInterruption)
    /// Configuration or runtime failure the user has to act on.
    case failed(CaptureError)
    /// This hardware cannot run two cameras at once (or we are in the Simulator).
    case unsupported

    var isRunning: Bool { self == .running }

    /// Whether a preview can meaningfully be shown right now.
    var canShowPreview: Bool {
        switch self {
        case .running, .interrupted: true
        case .idle, .configuring, .failed, .unsupported: false
        }
    }
}

/// Where a recording is in its lifecycle.
enum RecordingPhase: Equatable, Sendable {
    case idle
    /// Writers are being created; the first frame has not landed yet.
    case starting
    case recording
    /// Writers are flushing. Files are not on disk until this completes.
    case finishing

    var isActive: Bool {
        switch self {
        case .recording, .starting: true
        case .idle, .finishing: false
        }
    }

    /// Whether the record button should be disabled to avoid double-triggering.
    var isTransitioning: Bool {
        switch self {
        case .starting, .finishing: true
        case .idle, .recording: false
        }
    }
}

/// What the capture graph actually negotiated with the hardware.
///
/// Surfaced in the UI (and the logs) because on a MultiCam session the answer is
/// genuinely device-dependent — asking for 4K does not mean getting it.
struct NegotiatedConfiguration: Equatable, Sendable {
    var quality: VideoQuality
    var frameRate: Int
    /// Pixel dimensions of each camera's delivered buffers, before composition.
    var frontDimensions: CGSize
    var rearDimensions: CGSize
    /// Pixel dimensions of the merged file.
    var mergedDimensions: CGSize
    /// `AVCaptureMultiCamSession.hardwareCost` after configuration. Must be ≤ 1.
    var hardwareCost: Float
    /// `AVCaptureMultiCamSession.systemPressureCost` after configuration.
    var systemPressureCost: Float
    /// `true` when the request had to be reduced to fit the hardware budget.
    var wasDowngraded: Bool
    /// The quality originally requested, when it differs from what was granted.
    var requestedQuality: VideoQuality

    static let unknown = NegotiatedConfiguration(
        quality: .hd1080,
        frameRate: 30,
        frontDimensions: .zero,
        rearDimensions: .zero,
        mergedDimensions: .zero,
        hardwareCost: 0,
        systemPressureCost: 0,
        wasDowngraded: false,
        requestedQuality: .hd1080
    )
}

/// An immutable snapshot of the capture engine, safe to hand to the main actor.
///
/// The engine builds one of these on its own queue and publishes it; the view
/// model never reaches back into `AVFoundation` objects. That one-way flow is
/// what keeps the 60 fps path free of cross-actor hops.
struct CaptureStatus: Equatable, Sendable {
    var phase: SessionPhase = .idle
    var recording: RecordingPhase = .idle

    /// Elapsed recorded time, derived from written sample timestamps rather than
    /// a wall clock, so it stays truthful if frames are dropped.
    var recordedDuration: TimeInterval = 0

    var negotiated: NegotiatedConfiguration = .unknown

    var availableLenses: [LensOption] = []
    var activeLens: CameraLens = .wide

    var isTorchAvailable: Bool = false
    var isTorchOn: Bool = false

    /// Exposure bias in EV, and the range the active device allows.
    var exposureBias: Float = 0
    var exposureBiasRange: ClosedRange<Float> = -2...2

    var thermalState: ThermalLevel = .nominal

    /// Frames the compositor could not keep up with. Non-zero means the user is
    /// asking for more than the device can sustain.
    var droppedFrames: Int = 0

    static let unsupported = CaptureStatus(phase: .unsupported)
}

/// A `Sendable` mirror of `ProcessInfo.ThermalState`.
enum ThermalLevel: Int, Equatable, Sendable, Comparable {
    case nominal
    case fair
    case serious
    case critical

    static func < (lhs: ThermalLevel, rhs: ThermalLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var shouldWarnUser: Bool { self >= .serious }

    var message: String? {
        switch self {
        case .nominal, .fair:
            nil
        case .serious:
            String(localized: "Device is getting warm — quality may be reduced.", comment: "Thermal warning")
        case .critical:
            String(localized: "Device is too hot. Recording will stop to let it cool.", comment: "Thermal warning")
        }
    }
}
