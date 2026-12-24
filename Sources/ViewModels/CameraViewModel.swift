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

    var captionClip: CaptionClip?
    private var preparingEditor = false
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

    private(set) var screenStep: ScreenStep = .camera
    private var screen: (any ScreenControl)?
    private var intro: RecordingResult?
    private var demo: URL?
    private var inBackground = false
    private var screenID = UUID()
    private var pendingNotice: String?
    @ObservationIgnored private var screenWatch: Task<Void, Never>?

    var offersScreen: Bool {
        if #available(iOS 27.0, *) {
            return screenStep == .camera && intro == nil && status.recording == .recording
                && status.phase.isRunning
        }
        return false
    }

    func chooseScreen() {
        guard #available(iOS 27.0, *), offersScreen, !LaunchArgument.isUITesting else { return }
        guard !settingsStore.settings.saveIndividualStreams else {
            showToast(kind: .info, title: "Screen requires a single clip",
                      detail: "Turn off Save Original Streams before recording.")
            return
        }
        guard appEnvironment.storage.hasRoomToRecord else {
            showToast(kind: .warning, title: "Not enough storage for Screen", detail: nil)
            return
        }
        guard status.recordedDuration >= 1 else {
            showToast(kind: .info, title: "Record one second first", detail: nil)
            return
        }
        let id = UUID()
        screenID = id
        let url = appEnvironment.fileStore.directory.appending(path: "Screen-\(id).mov")
        screen = ScreenSession(url: url, selected: { [weak self] in
            guard let self, screenID == id, screenStep == .choosing, !inBackground else { return }
            screenStep = .closingCamera
            stopRecording()
        }, ended: { [weak self] reason in
            guard let self, screenID == id else { return }
            endScreen(reason)
        })
        screenStep = .choosing
        screen?.present()
    }

    private func prepareScreen(_ result: RecordingResult) async {
        guard let screen, let engine = engine as? CaptureEngine,
              result.files.count == 1, result.files.first?.kind == .merged else {
            resetPicker()
            await save(result)
            return
        }
        intro = result
        screenStep = .preparing
        await engine.pauseForScreen()
        guard screenStep == .preparing else { return }
        guard !inBackground else { endScreen("Wait for the swipe prompt before leaving."); return }
        do {
            try await screen.prepare()
            guard screenStep == .preparing else { return }
            screenStep = .ready
            appEnvironment.setIdleTimerDisabled(true)
            screenWatch = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    guard let self, !Task.isCancelled else { return }
                    appEnvironment.storage.refresh()
                    if appEnvironment.storage.isCriticallyLow || appEnvironment.conditions.mustStopRecording {
                        endScreen("Screen capture stopped for storage or temperature.")
                        return
                    }
                }
            }
        } catch {
            if screenStep == .preparing { endScreen(error.localizedDescription) }
        }
    }

    private func resetPicker() {
        let previous = screen
        screen = nil
        screenID = UUID()
        screenStep = .camera
        Task { _ = await previous?.finish() }
    }

    func endScreen(_ reason: String? = nil) {
        if screenStep == .choosing {
            resetPicker()
            if let reason { showToast(kind: .warning, title: "Screen", detail: reason) }
            return
        }
        guard [.preparing, .ready, .capturing].contains(screenStep), let screen else { return }
        let expected = screenStep == .capturing
        screenWatch?.cancel()
        screen.seal()
        screenStep = .closingScreen
        screenID = UUID()
        self.screen = nil
        Task {
            demo = await screen.finish()
            appEnvironment.setIdleTimerDisabled(false)
            pendingNotice = reason
            if expected && demo == nil { pendingNotice = "No usable screen frames. Camera footage retained." }
            if let demo {
                let audio = try? await AVURLAsset(url: demo).loadTracks(withMediaType: .audio)
                if audio?.isEmpty != false { pendingNotice = "No microphone track in screen clip." }
            }
            screenStep = .returning
            if !inBackground { resumeAfterScreen() }
            else { engine.stop() }
        }
    }

    func willReturn() {
        if screenStep == .capturing { endScreen() }
    }

    private func resumeAfterScreen() {
        guard screenStep == .returning, !inBackground else { return }
        // Keep the overlay until the real capture session is running again.
        screenStep = .restarting
        restartCamera()
        Task {
            for _ in 0..<100 {
                guard screenStep == .restarting else { return }
                if inBackground || appEnvironment.conditions.mustStopRecording { break }
                if status.phase.isRunning && engine.currentStatus.phase.isRunning && status.recording == .idle {
                    appEnvironment.storage.refresh()
                    guard appEnvironment.storage.hasRoomToRecord else { break }
                    screenStep = .camera
                    startRecording()
                    if let pendingNotice {
                        showToast(kind: .warning, title: "Screen", detail: pendingNotice)
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard screenStep == .restarting else { return }
            await finishTake(nil)
        }
    }

    private func finishTake(_ outro: RecordingResult?) async {
        guard let intro, screenStep != .exporting else { return }
        screenStep = .exporting
        stopWatchdog()
        appEnvironment.setIdleTimerDisabled(true)
        defer {
            self.intro = nil
            demo = nil
            pendingNotice = nil
            screenStep = .camera
            appEnvironment.setIdleTimerDisabled(false)
        }
        let store = appEnvironment.fileStore
        let pieces = intro.files.map(\.url) + [demo].compactMap { $0 } + (outro?.files.map(\.url) ?? [])
        guard pieces.count > 1, #available(iOS 27.0, *) else {
            await save(intro)
            return
        }
        let output = store.directory.appending(path: "HeyGluco-\(UUID()).mov")
        do {
            let joined = try await TakeExporter.join(pieces, screen: demo, gluco: layout.showsGluco, animated: layout.animatesGluco,
                                                       placement: layout.glucoPlacement,
                                                       entrySeconds: settingsStore.settings.entryCoverSeconds,
                                                       coverSeconds: settingsStore.settings.returnCoverSeconds,
                                                       destination: output)
            let bytes = (try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard bytes > 0 else { throw CocoaError(.fileWriteUnknown) }
            await save(RecordingResult(startedAt: intro.startedAt, duration: joined.duration, files: [
                RecordedFile(kind: .merged, url: output, byteCount: Int64(bytes))
            ]), cuts: joined.cuts, protected: joined.protected)
            // PhotoLibraryService moves the output on success. Keep the sources
            // if saving failed so there is still a recovery path.
            if captionClip?.url == output || !FileManager.default.fileExists(atPath: output.path(percentEncoded: false)) {
                for part in pieces { store.removeIfPresent(part) }
            }
        } catch {
            store.removeIfPresent(output)
            let failed = await appEnvironment.photoLibrary.save(videosAt: pieces)
            showToast(kind: .warning, title: "Could not combine clips",
                      detail: failed.isEmpty ? "Separate clips saved to Photos." : "Check Photos and Documents/Recordings.")
        }
    }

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
        inBackground = true
        switch screenStep {
        case .ready:
            screenStep = .capturing
            screen?.begin()
            return
        case .choosing: resetPicker()
        case .preparing: endScreen("Screen capture cancelled before it was ready."); return
        case .closingCamera, .capturing, .closingScreen, .returning: return
        case .restarting, .exporting, .camera: break
        }
        if status.recording.isActive {
            stopRecording()
        }
        engine.stop()
        appEnvironment.setIdleTimerDisabled(false)
    }

    func handleForegrounding() {
        inBackground = false
        guard captionClip == nil else { return }
        if screenStep == .capturing { endScreen(); return }
        if screenStep == .returning { resumeAfterScreen(); return }
        guard screenStep == .camera || screenStep == .exporting else { return }
        restartCamera()
    }

    private func restartCamera() {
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
        layout.glucoPlacement = settingsStore.settings.glucoPlacement.bounded
        layout.animatesGluco = settingsStore.settings.animatesGluco
        layout.showsGluco = settingsStore.settings.showsGluco
        engine.apply(settings: settingsStore.settings)
    }

    // MARK: - Derived state

    var isRecording: Bool { status.recording.isActive }

    var canToggleRecording: Bool {
        captionClip == nil && !preparingEditor && screenStep == .camera && status.phase.isRunning && !status.recording.isTransitioning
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
        if newLayout == .solo { updated.soloSource = layout.dominantSource }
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
            if screenStep == .closingCamera {
                await prepareScreen(result)
            } else if intro != nil {
                await finishTake(result)
            } else {
                if screenStep == .choosing { resetPicker() }
                await save(result)
            }

        case .recordingFailed(let error):
            if screenStep == .closingCamera || screenStep == .choosing { resetPicker() }
            if intro != nil { await finishTake(nil) }
            appEnvironment.haptics.failure()
            appEnvironment.setIdleTimerDisabled(false)
            present(error)

        case .captureFailed(let error):
            if screenStep == .closingCamera || screenStep == .choosing { resetPicker() }
            if intro != nil && (screenStep == .camera || screenStep == .restarting) { await finishTake(nil) }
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

    private func save(_ result: RecordingResult, cuts: [TimeInterval] = [], protected: [QuietSpan] = []) async {
        guard !result.files.isEmpty else { return }

        let urls = result.files.map(\.url)
        var failures: [(url: URL, error: RecordingError)] = []
        if (UserDefaults.standard.bool(forKey: "smart.editor") || settingsStore.settings.autoCaptions || UserDefaults.standard.bool(forKey: "product.editor") || UserDefaults.standard.bool(forKey: "social.editor")), !LaunchArgument.isUITesting,
           let merged = result.files.first(where: { $0.kind == .merged }), !inBackground {
            preparingEditor = true
            defer { preparingEditor = false }
            // Keep a playable file until the editor closes, without reading Photos.
            do {
                try await appEnvironment.photoLibrary.save(videoAt: merged.url, deletingSource: false)
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent("Captions-\(UUID().uuidString).mov")
                let file: URL
                do {
                    try FileManager.default.moveItem(at: merged.url, to: temp)
                    file = temp
                } catch { file = merged.url }
                engine.stop()
                captionClip = CaptionClip(url: file, cuts: cuts, transcribe: settingsStore.settings.autoCaptions, protected: protected)
            } catch {
                failures.append((merged.url, error))
            }
            let other = await appEnvironment.photoLibrary.save(videosAt: urls.filter { $0 != merged.url })
            failures.append(contentsOf: other)
        } else {
            failures = await appEnvironment.photoLibrary.save(videosAt: urls)
        }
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

    func closeCaptions(_ clip: CaptionClip) {
        guard captionClip?.id == clip.id else { return }
        captionClip = nil
        // Only presented after Photos confirms ownership of an independent copy.
        appEnvironment.fileStore.removeIfPresent(clip.url)
        if !inBackground { restartCamera() }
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
