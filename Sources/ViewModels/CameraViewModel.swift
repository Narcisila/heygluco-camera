import AVFoundation
import CoreGraphics
import Foundation
import Observation
import SwiftUI

/// A transient message shown over the camera.
struct ToastMessage: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case info
        case success
        case warning
        case failure
    }

    let id = UUID()
    var kind: Kind
    var title: String
    var detail: String?

    var symbolName: String {
        switch kind {
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .failure: "xmark.octagon.fill"
        }
    }
}

/// Where the tap-to-focus reticle should be drawn.
struct FocusIndicator: Identifiable, Equatable {
    let id = UUID()
    /// Position within the preview, in that view's own coordinate space.
    var point: CGPoint
    var source: CameraSource
}

/// The camera screen's state and behaviour.
///
/// Sits between the SwiftUI views and the capture engine, and is the only place
/// that knows about both. It consumes the engine's status and event streams,
/// keeps the persisted settings in step, and owns the policy decisions the
/// engine deliberately has no opinion on — whether there is room to record,
/// whether the device is too hot to continue, what to do with a finished file.
@MainActor
@Observable
final class CameraViewModel {

    // MARK: - Published state

    private(set) var status: CaptureStatus
    private(set) var toast: ToastMessage?
    private(set) var focusIndicator: FocusIndicator?

    /// The live arrangement. Writing this pushes it to the engine and persists
    /// the picture-in-picture position.
    var layout: LayoutConfiguration {
        didSet {
            guard layout != oldValue else { return }
            engine.apply(layout: layout)
            settingsStore.rememberPiPPlacement(layout.pip)
        }
    }

    /// `true` while the exposure slider is on screen.
    var isExposureControlVisible = false

    // MARK: - Dependencies

    @ObservationIgnored private let engine: any CaptureEngineProtocol
    @ObservationIgnored private let appEnvironment: AppEnvironment
    @ObservationIgnored private let settingsStore: SettingsStore
    @ObservationIgnored private let orientation: InterfaceOrientationTracker

    /// Preview layers are created here, once, and outlive any individual view.
    /// Recreating them on every SwiftUI update would tear down the capture
    /// connections along with them.
    @ObservationIgnored let previewLayers: PreviewLayerPair

    @ObservationIgnored private var streamTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var toastDismissTask: Task<Void, Never>?
    @ObservationIgnored private var focusDismissTask: Task<Void, Never>?
    @ObservationIgnored private var watchdogTask: Task<Void, Never>?
    @ObservationIgnored private var hasStarted = false

    // MARK: - Init

    init(
        appEnvironment: AppEnvironment,
        orientation: InterfaceOrientationTracker,
        engine: (any CaptureEngineProtocol)? = nil
    ) {
        self.appEnvironment = appEnvironment
        self.settingsStore = appEnvironment.settings
        self.orientation = orientation
        self.engine = engine ?? Self.makeEngine(fileStore: appEnvironment.fileStore)
        self.layout = appEnvironment.settings.settings.initialLayoutConfiguration
        self.previewLayers = PreviewLayerPair(
            front: AVCaptureVideoPreviewLayer(),
            rear: AVCaptureVideoPreviewLayer()
        )
        self.status = self.engine.currentStatus
    }

    deinit {
        for task in streamTasks { task.cancel() }
        toastDismissTask?.cancel()
        focusDismissTask?.cancel()
        watchdogTask?.cancel()
    }

    /// Uses the mock engine when UI testing, or whenever the hardware cannot do
    /// MultiCam at all — including every Simulator.
    private static func makeEngine(fileStore: RecordingFileStore) -> any CaptureEngineProtocol {
        if LaunchArgument.isUITesting || !AVCaptureMultiCamSession.isMultiCamSupported {
            return MockCaptureEngine()
        }
        return CaptureEngine(fileStore: fileStore)
    }

    // MARK: - Lifecycle

    /// Starts the session. Safe to call repeatedly — the view's `task` modifier
    /// will re-run on any identity change.
    func startIfNeeded() {
        guard !hasStarted else { return }
        hasStarted = true

        engine.prepare(previewLayers: previewLayers)
        observeStreams()

        engine.setRotation(angle: orientation.videoRotationAngle)
        engine.start(
            previewLayers: previewLayers,
            settings: settingsStore.settings,
            layout: layout
        )
        appEnvironment.haptics.prepare()
    }

    func stop() {
        engine.stop()
        appEnvironment.setIdleTimerDisabled(false)
    }

    /// Called when the app leaves the foreground.
    ///
    /// A running recording is finished rather than dropped: iOS suspends the
    /// capture session on backgrounding regardless, so the choice is between a
    /// saved file and a lost one.
    func handleBackgrounding() {
        if status.recording.isActive {
            stopRecording()
        }
        engine.stop()
        appEnvironment.setIdleTimerDisabled(false)
    }

    func handleForegrounding() {
        appEnvironment.storage.refresh()
        engine.setRotation(angle: orientation.videoRotationAngle)
        engine.start(
            previewLayers: previewLayers,
            settings: settingsStore.settings,
            layout: layout
        )
    }

    func handleOrientationChange() {
        engine.setRotation(angle: orientation.videoRotationAngle)
    }

    /// Pushes changed settings into the running session.
    func applyLatestSettings() {
        appEnvironment.haptics.isEnabled = settingsStore.settings.hapticsEnabled
        layout.showsGluco = settingsStore.settings.showsGluco
        engine.apply(settings: settingsStore.settings)
    }

    // MARK: - Derived state

    var isRecording: Bool { status.recording.isActive }

    var canToggleRecording: Bool {
        status.phase.isRunning && !status.recording.isTransitioning
    }

    var formattedDuration: String {
        Formatters.recordingDuration(status.recordedDuration)
    }

    /// The aspect ratio the preview must adopt so its framing matches the file.
    ///
    /// The preview is letterboxed to this rather than filling the phone's taller
    /// screen, which is what lets ``LayoutSolver`` produce one solution that is
    /// correct for both.
    var previewAspect: CGFloat {
        orientation.isLandscape ? 16.0 / 9.0 : 9.0 / 16.0
    }

    /// Free space, and roughly how much recording time that buys.
    var storageSummary: String {
        let available = appEnvironment.storage.availableBytes
        let plan = currentPlan()
        guard let remaining = Formatters.remainingRecordingTime(
            availableBytes: available,
            bitsPerSecond: plan.totalBitsPerSecond
        ) else {
            return Formatters.storage(available)
        }
        return "\(Formatters.storage(available)) · \(remaining)"
    }

    var availableLenses: [LensOption] { status.availableLenses }

    var showsLensPicker: Bool {
        status.availableLenses.count > 1 && (layout.layout != .solo || layout.dominantSource == .rear)
    }

    // MARK: - Actions

    func toggleRecording() {
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    func startRecording() {
        guard canToggleRecording else { return }

        appEnvironment.storage.refresh()
        guard appEnvironment.storage.hasRoomToRecord else {
            appEnvironment.haptics.failure()
            present(
                RecordingError.notEnoughStorage(
                    requiredBytes: StorageMonitor.minimumFreeBytesToRecord,
                    availableBytes: appEnvironment.storage.availableBytes
                )
            )
            return
        }

        if appEnvironment.conditions.mustStopRecording {
            appEnvironment.haptics.failure()
            showToast(
                kind: .warning,
                title: String(localized: "Too hot to record", comment: "Toast"),
                detail: ThermalLevel.critical.message
            )
            return
        }

        if appEnvironment.conditions.isBatteryCritical {
            showToast(
                kind: .warning,
                title: String(localized: "Battery low", comment: "Toast"),
                detail: String(localized: "Recording may stop if the battery runs out.", comment: "Toast detail")
            )
        }

        // Asked for here rather than at launch so the very first prompt the user
        // sees is about the camera, not their photo library.
        Task { await appEnvironment.permissions.requestPhotoLibraryAdd() }

        appEnvironment.haptics.recordingStarted()
        appEnvironment.setIdleTimerDisabled(true)
        appEnvironment.storage.startPolling()
        startWatchdog()

        engine.startRecording(
            RecordingRequest(
                layout: layout,
                settings: settingsStore.settings,
                rotationAngle: orientation.videoRotationAngle,
                startedAt: Date()
            )
        )
    }

    func stopRecording() {
        guard status.recording.isActive else { return }
        appEnvironment.haptics.recordingStopped()
        stopWatchdog()
        engine.stopRecording()
    }

    private func stopWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = nil
        appEnvironment.storage.stopPolling()
        appEnvironment.setIdleTimerDisabled(false)
    }

    /// Watches the two conditions that must end a recording early.
    ///
    /// Both are polled rather than observed because neither has a notification
    /// that fires often enough to be useful: free space only changes as *this*
    /// app writes to it, and thermal state can sit at critical for a while
    /// before the system posts again. A second is fast enough to stop before the
    /// disk actually fills, which is what lets the file still be finalized.
    private func startWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.isRecording else { return }

                if appEnvironment.conditions.mustStopRecording {
                    Log.ui.notice("Stopping recording — thermal state is critical")
                    stopRecording()
                    showToast(
                        kind: .warning,
                        title: String(localized: "Recording stopped", comment: "Toast"),
                        detail: ThermalLevel.critical.message
                    )
                    return
                }

                if appEnvironment.storage.isCriticallyLow {
                    Log.ui.notice("Stopping recording — free space is critically low")
                    stopRecording()
                    showToast(
                        kind: .warning,
                        title: String(localized: "Recording stopped", comment: "Toast"),
                        detail: String(
                            localized: "Storage is nearly full. What you recorded so far has been saved.",
                            comment: "Toast detail"
                        )
                    )
                    return
                }
            }
        }
    }

    func select(layout newLayout: VideoLayout) {
        guard layout.layout != newLayout else { return }
        appEnvironment.haptics.selectionChanged()
        var updated = layout
        if newLayout == .solo { updated.splitPrimary = layout.dominantSource }
        updated.layout = newLayout
        layout = updated
    }

    func swapCameras() {
        appEnvironment.haptics.selectionChanged()
        layout.swapSources()
    }

    func cyclePiPSize() {
        appEnvironment.haptics.windowSnapped()
        layout.pip.size = layout.pip.size.next
    }

    func movePiP(to normalizedCenter: CGPoint) {
        layout.pip.normalizedCenter = normalizedCenter
    }

    func select(lens: CameraLens) {
        guard status.activeLens != lens else { return }
        appEnvironment.haptics.selectionChanged()
        engine.selectRearLens(lens)
    }

    func toggleTorch() {
        guard status.isTorchAvailable else { return }
        appEnvironment.haptics.selectionChanged()
        engine.setTorch(enabled: !status.isTorchOn)
    }

    func toggleMirror() {
        appEnvironment.haptics.selectionChanged()
        settingsStore.settings.mirrorFrontCamera.toggle()
        engine.apply(settings: settingsStore.settings)
    }

    func setExposureBias(_ ev: Float) {
        engine.setExposureBias(ev, on: layout.dominantSource)
    }

    /// Handles a tap on a preview.
    ///
    /// - Parameters:
    ///   - viewPoint: where the tap landed, in the preview view's coordinates.
    ///   - source: which camera was tapped.
    func focus(atViewPoint viewPoint: CGPoint, in size: CGSize, on source: CameraSource) {
        guard size.width > 0, size.height > 0 else { return }

        // Converting through the preview layer rather than doing the maths by
        // hand is what keeps focus accurate under `.resizeAspectFill` cropping.
        let layer = previewLayers.layer(for: source)
        let devicePoint = layer.captureDevicePointConverted(fromLayerPoint: viewPoint)

        engine.focusAndExpose(at: devicePoint, on: source)
        appEnvironment.haptics.windowSnapped()

        focusIndicator = FocusIndicator(point: viewPoint, source: source)
        focusDismissTask?.cancel()
        focusDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            self?.focusIndicator = nil
        }
    }

    // MARK: - Streams

    private func observeStreams() {
        streamTasks.append(
            Task { [weak self] in
                guard let stream = self?.engine.statusUpdates else { return }
                for await status in stream {
                    guard let self else { return }
                    self.status = status
                }
            }
        )

        streamTasks.append(
            Task { [weak self] in
                guard let stream = self?.engine.events else { return }
                for await event in stream {
                    guard let self else { return }
                    await self.handle(event)
                }
            }
        )
    }

    private func handle(_ event: CaptureEvent) async {
        switch event {
        case .sessionStarted(let negotiated):
            Log.ui.info(
                "Session running at \(negotiated.quality.displayName, privacy: .public) @\(negotiated.frameRate)"
            )

        case .configurationDowngraded(let requested, let granted):
            showToast(
                kind: .info,
                title: String(localized: "Using \(granted.displayName)", comment: "Toast"),
                detail: String(
                    localized: "\(requested.displayName) isn’t available with both cameras running on this device.",
                    comment: "Toast detail"
                )
            )

        case .recordingStarted:
            break

        case .recordingFinished(let result):
            await save(result)

        case .recordingFailed(let error):
            appEnvironment.haptics.failure()
            appEnvironment.setIdleTimerDisabled(false)
            present(error)

        case .captureFailed(let error):
            appEnvironment.haptics.failure()
            present(error)

        case .interrupted(let interruption):
            showToast(
                kind: .warning,
                title: String(localized: "Camera paused", comment: "Toast"),
                detail: interruption.message
            )

        case .interruptionEnded:
            showToast(
                kind: .info,
                title: String(localized: "Camera resumed", comment: "Toast"),
                detail: nil
            )
        }
    }

    // MARK: - Saving

    private func save(_ result: RecordingResult) async {
        guard !result.files.isEmpty else { return }

        let failures = await appEnvironment.photoLibrary.save(videosAt: result.files.map(\.url))
        appEnvironment.storage.refresh()

        if failures.isEmpty {
            appEnvironment.haptics.success()
            showToast(
                kind: .success,
                title: String(localized: "Saved to Photos", comment: "Toast"),
                detail: savedDetail(for: result)
            )
        } else if failures.count == result.files.count {
            appEnvironment.haptics.failure()
            present(failures[0].error)
        } else {
            appEnvironment.haptics.warning()
            showToast(
                kind: .warning,
                title: String(localized: "Partly saved", comment: "Toast"),
                detail: String(
                    localized: "\(result.files.count - failures.count) of \(result.files.count) files reached Photos. The rest are in the app’s Documents folder.",
                    comment: "Toast detail"
                )
            )
        }
    }

    private func savedDetail(for result: RecordingResult) -> String {
        let duration = Formatters.recordingDuration(result.duration)
        let size = Formatters.storage(result.totalBytes)
        if result.files.count > 1 {
            return String(
                localized: "\(result.files.count) files · \(duration) · \(size)",
                comment: "Toast detail"
            )
        }
        return "\(duration) · \(size)"
    }

    // MARK: - Toasts

    private func present(_ error: some LocalizedError) {
        showToast(
            kind: .failure,
            title: error.errorDescription ?? String(localized: "Something went wrong", comment: "Toast"),
            detail: error.recoverySuggestion
        )
    }

    private func showToast(kind: ToastMessage.Kind, title: String, detail: String?) {
        toast = ToastMessage(kind: kind, title: title, detail: detail)
        toastDismissTask?.cancel()
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(kind == .failure ? 5 : 3))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    func dismissToast() {
        toastDismissTask?.cancel()
        toast = nil
    }

    /// The plan the next recording would use, for the storage estimate.
    private func currentPlan() -> RecordingPlan {
        RecordingPlan.make(
            quality: status.negotiated.quality,
            frameRate: settingsStore.settings.frameRate,
            codec: settingsStore.settings.codec,
            rotationAngle: orientation.videoRotationAngle,
            saveIndividualStreams: settingsStore.settings.saveIndividualStreams
        )
    }
}
