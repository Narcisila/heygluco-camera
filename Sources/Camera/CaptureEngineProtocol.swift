import AVFoundation
import CoreGraphics
import Foundation

/// One file produced by a recording.
struct RecordedFile: Equatable, Sendable {
    var kind: RecordingChannelKind
    var url: URL
    var byteCount: Int64
}

/// The outcome of a completed recording.
struct RecordingResult: Equatable, Sendable {
    var startedAt: Date
    var duration: TimeInterval
    var files: [RecordedFile]

    var mergedFile: RecordedFile? {
        files.first { $0.kind == .merged }
    }

    var totalBytes: Int64 {
        files.reduce(0) { $0 + $1.byteCount }
    }
}

/// Things that happen once, as opposed to state that can be sampled.
///
/// Kept separate from ``CaptureStatus`` because a snapshot stream cannot carry
/// one-shot outcomes reliably — coalescing two snapshots is fine, coalescing two
/// "recording finished" events loses a file.
enum CaptureEvent: Equatable, Sendable {
    case sessionStarted(NegotiatedConfiguration)
    case recordingStarted
    case recordingFinished(RecordingResult)
    case recordingFailed(RecordingError)
    case captureFailed(CaptureError)
    /// The requested quality did not fit the hardware budget and was reduced.
    case configurationDowngraded(requested: VideoQuality, granted: VideoQuality)
    case interrupted(CaptureInterruption)
    case interruptionEnded
}

/// Carries the two preview layers from the main actor to the capture queue.
///
/// `AVCaptureVideoPreviewLayer` is not `Sendable`, and this is the one place the
/// two worlds have to meet: connections can only be added inside the session's
/// configuration block, which runs on the capture queue.
///
/// The invariant that makes the `@unchecked` conformance sound: layers are
/// created on the main actor and handed over once; the capture queue passes them
/// to `AVCaptureConnection` and reads nothing from them. All geometry, contents
/// and layout stay main-actor-only.
struct PreviewLayerPair: @unchecked Sendable {
    let front: AVCaptureVideoPreviewLayer
    let rear: AVCaptureVideoPreviewLayer

    func layer(for source: CameraSource) -> AVCaptureVideoPreviewLayer {
        switch source {
        case .front: front
        case .rear: rear
        }
    }
}

/// What a recording should produce.
struct RecordingRequest: Equatable, Sendable {
    var layout: LayoutConfiguration
    var settings: AppSettings
    /// Clockwise rotation, in degrees, to bake into the output. Fixed for the
    /// whole recording — see ``CaptureEngine`` for why rotation locks but layout
    /// does not.
    var rotationAngle: CGFloat
    var startedAt: Date
}

/// The capture pipeline's interface, as seen by the view model.
///
/// Every method is fire-and-forget: calls hop to the capture queue and results
/// come back through ``statusUpdates`` and ``events``. That one-way flow is what
/// keeps the 60 fps frame path free of cross-actor hops, and it means the view
/// model never holds an `AVFoundation` object.
protocol CaptureEngineProtocol: AnyObject, Sendable {

    /// Coalescing stream of engine state. Buffers only the newest value — a
    /// consumer that falls behind should see the present, not a backlog.
    var statusUpdates: AsyncStream<CaptureStatus> { get }

    /// Non-coalescing stream of one-shot outcomes.
    var events: AsyncStream<CaptureEvent> { get }

    /// Most recent status, for the initial render before the stream ticks.
    var currentStatus: CaptureStatus { get }

    /// Binds the preview layers to the underlying session *without* creating
    /// automatic connections, which is a precondition for wiring them up by hand
    /// in a MultiCam session.
    ///
    /// Separate from ``start(previewLayers:settings:layout:)`` because it must
    /// happen on the main actor — it touches `CALayer` state — while the rest of
    /// configuration must not.
    @MainActor
    func prepare(previewLayers: PreviewLayerPair)

    /// Configures the graph and starts delivering frames.
    func start(previewLayers: PreviewLayerPair, settings: AppSettings, layout: LayoutConfiguration)

    /// Stops the session and releases the cameras.
    func stop()

    /// Applies settings that can change while running (mirroring, torch policy).
    /// Resolution and frame-rate changes reconfigure the session in place.
    func apply(settings: AppSettings)

    /// Updates the composition used for recording. Takes effect on the next
    /// frame, including mid-recording.
    func apply(layout: LayoutConfiguration)

    /// Sets the clockwise rotation for previews and, when idle, for capture.
    func setRotation(angle: CGFloat)

    /// Focuses and meters at a point in the device's coordinate space (0–1).
    func focusAndExpose(at devicePoint: CGPoint, on source: CameraSource)

    /// Sets exposure compensation in EV.
    func setExposureBias(_ ev: Float, on source: CameraSource)

    func setTorch(enabled: Bool)

    /// Switches the rear lens, reconfiguring the session in place.
    func selectRearLens(_ lens: CameraLens)

    func startRecording(_ request: RecordingRequest)

    func stopRecording()
}
