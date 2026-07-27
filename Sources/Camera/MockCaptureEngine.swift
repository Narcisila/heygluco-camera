import AVFoundation
import CoreGraphics
import Foundation
import Synchronization

/// A capture engine that pretends.
///
/// `AVCaptureMultiCamSession` does not exist in the Simulator, so without this
/// the entire UI would be untestable and un-previewable — every SwiftUI preview
/// and every UI test would be stuck on an "unsupported device" screen. It
/// records nothing and produces no files, but it moves through exactly the same
/// state machine, which is what the interface layer is actually being tested
/// against.
///
/// Selected at launch by ``LaunchArgument/useMockCamera``.
final class MockCaptureEngine: CaptureEngineProtocol, @unchecked Sendable {

    let statusUpdates: AsyncStream<CaptureStatus>
    let events: AsyncStream<CaptureEvent>

    private let statusContinuation: AsyncStream<CaptureStatus>.Continuation
    private let eventContinuation: AsyncStream<CaptureEvent>.Continuation
    private let statusStorage: Mutex<CaptureStatus>
    private let timerStorage = Mutex<Task<Void, Never>?>(nil)

    var currentStatus: CaptureStatus { statusStorage.withLock { $0 } }

    init() {
        var initial = CaptureStatus()
        initial.availableLenses = [
            LensOption(lens: .ultraWide, shortLabel: "0.5×"),
            LensOption(lens: .wide, shortLabel: "1×"),
            LensOption(lens: .telephoto, shortLabel: "5×"),
        ]
        initial.isTorchAvailable = true
        statusStorage = Mutex(initial)

        (statusUpdates, statusContinuation) = AsyncStream.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        (events, eventContinuation) = AsyncStream.makeStream(
            bufferingPolicy: .bufferingNewest(16)
        )
    }

    deinit {
        timerStorage.withLock { $0?.cancel() }
        statusContinuation.finish()
        eventContinuation.finish()
    }

    @MainActor
    func prepare(previewLayers: PreviewLayerPair) {}

    func start(previewLayers: PreviewLayerPair, settings: AppSettings, layout: LayoutConfiguration) {
        let negotiated = NegotiatedConfiguration(
            quality: settings.quality,
            frameRate: settings.frameRate.rawValue,
            frontDimensions: CGSize(width: settings.quality.longEdge, height: settings.quality.shortEdge),
            rearDimensions: CGSize(width: settings.quality.longEdge, height: settings.quality.shortEdge),
            mergedDimensions: CGSize(width: settings.quality.shortEdge, height: settings.quality.longEdge),
            hardwareCost: 0.62,
            systemPressureCost: 0.31,
            wasDowngraded: false,
            requestedQuality: settings.quality
        )
        mutate {
            $0.phase = .running
            $0.negotiated = negotiated
            $0.activeLens = settings.preferredRearLens
        }
        eventContinuation.yield(.sessionStarted(negotiated))
    }

    func stop() {
        mutate { $0.phase = .idle }
    }

    func apply(settings: AppSettings) {
        mutate {
            $0.negotiated.quality = settings.quality
            $0.negotiated.frameRate = settings.frameRate.rawValue
        }
    }

    func apply(layout: LayoutConfiguration) {}

    func setRotation(angle: CGFloat) {}

    func focusAndExpose(at devicePoint: CGPoint, on source: CameraSource) {}

    func setExposureBias(_ ev: Float, on source: CameraSource) {
        mutate { $0.exposureBias = ev }
    }

    func setTorch(enabled: Bool) {
        mutate { $0.isTorchOn = enabled }
    }

    func selectRearLens(_ lens: CameraLens) {
        mutate { $0.activeLens = lens }
    }

    func startRecording(_ request: RecordingRequest) {
        mutate {
            $0.recording = .recording
            $0.recordedDuration = 0
        }
        eventContinuation.yield(.recordingStarted)

        // Ticks the timer so the HUD can be exercised for real in UI tests.
        let task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled else { return }
                mutate { $0.recordedDuration += 0.1 }
            }
        }
        timerStorage.withLock { existing in
            existing?.cancel()
            existing = task
        }
    }

    func stopRecording() {
        timerStorage.withLock { task in
            task?.cancel()
            task = nil
        }
        let duration = currentStatus.recordedDuration
        mutate { $0.recording = .idle }

        eventContinuation.yield(
            .recordingFinished(
                RecordingResult(startedAt: Date(), duration: duration, files: [])
            )
        )
    }

    private func mutate(_ body: (inout CaptureStatus) -> Void) {
        let updated = statusStorage.withLock { status -> CaptureStatus in
            body(&status)
            return status
        }
        statusContinuation.yield(updated)
    }
}
