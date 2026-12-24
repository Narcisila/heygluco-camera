import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import Synchronization

/// Owns the `AVCaptureMultiCamSession` and everything hanging off it.
///
/// ### Threading contract
///
/// Two serial queues, and every stored property belongs to exactly one of them:
///
/// - **`sessionQueue`** owns the session, devices, inputs, outputs and
///   connections. All configuration happens here. It is never the main queue,
///   because `startRunning()` and format changes block for hundreds of
///   milliseconds.
/// - **`dataQueue`** owns the recording coordinator and receives every sample
///   buffer. Both video outputs and the audio output share it, so frames are
///   already serialised against each other with no lock in the hot path.
///
/// `status` is the one thing both queues touch, so it lives behind a `Mutex`.
/// Nothing else crosses. That is what the `@unchecked Sendable` conformance
/// rests on — not an assumption, an invariant enforced by keeping every mutable
/// property private and only touching it from its owning queue.
final class CaptureEngine: NSObject, CaptureEngineProtocol, @unchecked Sendable {

    // MARK: - Streams

    let statusUpdates: AsyncStream<CaptureStatus>
    let events: AsyncStream<CaptureEvent>

    private let statusContinuation: AsyncStream<CaptureStatus>.Continuation
    private let eventContinuation: AsyncStream<CaptureEvent>.Continuation

    private let statusStorage = Mutex(CaptureStatus())

    var currentStatus: CaptureStatus { statusStorage.withLock { $0 } }

    // MARK: - Queues

    private let sessionQueue = DispatchQueue(
        label: "ro.heygluco.camera.session",
        qos: .userInitiated
    )
    private let dataQueue = DispatchQueue(
        label: "ro.heygluco.camera.data",
        qos: .userInitiated,
        autoreleaseFrequency: .workItem
    )

    // MARK: - sessionQueue-owned state

    private let session = AVCaptureMultiCamSession()
    private let audioSessionController = AudioSessionController()
    private let deviceResolver = MultiCamDeviceSetResolver()
    private let fileStore: RecordingFileStore

    private var cameras: [CameraSource: CameraNode] = [:]
    private var audioInput: AVCaptureDeviceInput?
    private let audioOutput = AVCaptureAudioDataOutput()
    private var audioConnection: AVCaptureConnection?

    private var previewLayers: PreviewLayerPair?
    private var activeSettings: AppSettings = .default
    private var activeLayout = LayoutConfiguration()
    private var rotationAngle: CGFloat = 90
    private var isConfigured = false
    private var observers: NotificationObserverBag?

    // MARK: - dataQueue-owned state

    private var recorder: RecordingCoordinator?

    // MARK: - Shared state

    /// Maps each video output to its camera, for the delegate callback.
    ///
    /// Written on the session queue, read on the data queue, so it cannot be a
    /// plain dictionary: AVFoundation not delivering buffers during
    /// reconfiguration makes the race unlikely, not impossible, and an
    /// unsynchronised `Dictionary` read during a resize is undefined behaviour
    /// rather than a stale answer. An uncontended lock twice per frame costs
    /// nothing measurable.
    private let outputSources = Mutex<[ObjectIdentifier: CameraSource]>([:])

    /// Rotation is frozen for the duration of a recording, so a mid-take turn of
    /// the phone cannot change the encoded frame size.
    ///
    /// Behind a lock rather than owned by the data queue, because the session
    /// queue has to read it while applying rotation — and a `dataQueue.sync`
    /// from there would stall configuration behind a frame composite.
    private let isRecordingRotationLocked = Mutex(false)

    // MARK: - Lifecycle

    init(fileStore: RecordingFileStore = RecordingFileStore()) {
        self.fileStore = fileStore
        (statusUpdates, statusContinuation) = AsyncStream.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        (events, eventContinuation) = AsyncStream.makeStream(
            bufferingPolicy: .bufferingNewest(16)
        )
        super.init()
    }

    deinit {
        statusContinuation.finish()
        eventContinuation.finish()
    }

    // MARK: - CaptureEngineProtocol

    @MainActor
    func prepare(previewLayers: PreviewLayerPair) {
        // `setSessionWithNoConnection` is what makes manual wiring possible:
        // assigning `.session` instead would have AVFoundation create its own
        // connection to whichever input it likes, which in a two-camera session
        // is a coin flip.
        previewLayers.front.setSessionWithNoConnection(session)
        previewLayers.rear.setSessionWithNoConnection(session)
        previewLayers.front.videoGravity = .resizeAspectFill
        previewLayers.rear.videoGravity = .resizeAspectFill
    }

    func start(previewLayers: PreviewLayerPair, settings: AppSettings, layout: LayoutConfiguration) {
        sessionQueue.async { [self] in
            activeSettings = settings
            activeLayout = layout
            self.previewLayers = previewLayers

            guard AVCaptureMultiCamSession.isMultiCamSupported else {
                Log.capture.error("AVCaptureMultiCamSession is unsupported on this device")
                mutateStatus { $0.phase = .unsupported }
                eventContinuation.yield(.captureFailed(.multiCamUnsupported))
                return
            }

            if isConfigured {
                if !session.isRunning {
                    do {
                        try audioSessionController.activate()
                    } catch let error as CaptureError {
                        fail(with: error)
                        return
                    } catch {
                        fail(with: .audioSessionFailed(error.localizedDescription))
                        return
                    }
                    session.startRunning()
                    guard session.isRunning else {
                        fail(with: .runtimeError("Could not resume camera."))
                        return
                    }
                }
                mutateStatus { $0.phase = .running }
                return
            }

            mutateStatus { $0.phase = .configuring }

            do {
                try configureSession()
                isConfigured = true
                startObservingSession()
                session.startRunning()

                let negotiated = statusStorage.withLock { $0.negotiated }
                mutateStatus { $0.phase = .running }
                eventContinuation.yield(.sessionStarted(negotiated))
                if negotiated.wasDowngraded {
                    eventContinuation.yield(
                        .configurationDowngraded(
                            requested: negotiated.requestedQuality,
                            granted: negotiated.quality
                        )
                    )
                }
            } catch let error as CaptureError {
                fail(with: error)
            } catch {
                fail(with: .configurationFailed(error.localizedDescription))
            }
        }
    }

    func pauseForScreen() async {
        await withCheckedContinuation { continuation in
            sessionQueue.async { [self] in
                if session.isRunning { session.stopRunning() }
                mutateStatus { $0.phase = .idle }
                continuation.resume()
            }
        }
    }

    func stop() {
        sessionQueue.async { [self] in
            if session.isRunning { session.stopRunning() }
            audioSessionController.deactivate()
            mutateStatus { $0.phase = .idle }
        }
    }

    func apply(settings: AppSettings) {
        sessionQueue.async { [self] in
            let previous = activeSettings
            activeSettings = settings

            if previous.mirrorFrontCamera != settings.mirrorFrontCamera {
                applyMirroring()
            }
            if previous.preferredRearLens != settings.preferredRearLens {
                // Re-enter through the public path so the lens change goes
                // through the same availability check as the on-screen picker.
                selectRearLens(settings.preferredRearLens)
            }
            if previous.quality != settings.quality || previous.frameRate != settings.frameRate {
                reconfigureFormats()
            }
        }
    }

    func apply(layout: LayoutConfiguration) {
        sessionQueue.async { [self] in
            activeLayout = layout
        }
        dataQueue.async { [self] in
            recorder?.update(layout: layout)
        }
    }

    func setRotation(angle: CGFloat) {
        sessionQueue.async { [self] in
            rotationAngle = angle
            applyRotation()
        }
    }

    func focusAndExpose(at devicePoint: CGPoint, on source: CameraSource) {
        sessionQueue.async { [self] in
            guard let device = cameras[source]?.device else { return }
            configure(device) { device in
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                }
                if device.isFocusModeSupported(.autoFocus) {
                    device.focusMode = .autoFocus
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                }
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                // Re-enable the automatic behaviour so the shot does not stay
                // locked to whatever the user happened to tap.
                device.isSubjectAreaChangeMonitoringEnabled = true
            }
        }
    }

    func setExposureBias(_ ev: Float, on source: CameraSource) {
        sessionQueue.async { [self] in
            guard let device = cameras[source]?.device else { return }
            let clamped = min(max(ev, device.minExposureTargetBias), device.maxExposureTargetBias)
            configure(device) { $0.setExposureTargetBias(clamped) }
            mutateStatus { $0.exposureBias = clamped }
        }
    }

    func setTorch(enabled: Bool) {
        sessionQueue.async { [self] in
            guard let device = cameras[.rear]?.device, device.hasTorch, device.isTorchAvailable else { return }
            configure(device) { device in
                do {
                    if enabled {
                        // A moderate level runs far cooler than full power, which
                        // matters when two cameras are already heating the phone.
                        try device.setTorchModeOn(level: 0.7)
                    } else {
                        device.torchMode = .off
                    }
                } catch {
                    Log.capture.error("Torch failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            mutateStatus { $0.isTorchOn = device.torchMode != .off }
        }
    }

    func selectRearLens(_ lens: CameraLens) {
        sessionQueue.async { [self] in
            guard isConfigured, cameras[.rear]?.lens != lens else { return }
            guard let pair = deviceResolver.pair(preferring: lens), pair.lens == lens else {
                Log.capture.notice("Lens \(lens.rawValue, privacy: .public) is not pairable on this device")
                return
            }
            do throws(CaptureError) {
                try swapRearCamera(to: pair.rear, lens: lens)
                activeSettings.preferredRearLens = lens
                mutateStatus { $0.activeLens = lens }
            } catch {
                Log.capture.error("Lens switch failed: \(error.localizedDescription, privacy: .public)")
                eventContinuation.yield(.captureFailed(error))
            }
        }
    }

    func startRecording(_ request: RecordingRequest) {
        sessionQueue.async { [self] in
            guard case .running = statusStorage.withLock({ $0.phase }) else { return }

            let negotiated = statusStorage.withLock { $0.negotiated }
            let plan = RecordingPlan.make(
                quality: negotiated.quality,
                frameRate: request.settings.frameRate,
                codec: request.settings.codec,
                rotationAngle: request.rotationAngle,
                saveIndividualStreams: request.settings.saveIndividualStreams
            )
            let audioSettings = AudioWriterSettings(
                values: audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov)
            )

            mutateStatus { $0.recording = .starting }

            dataQueue.async { [self] in
                guard recorder == nil else { return }
                do {
                    recorder = try RecordingCoordinator(
                        request: request,
                        plan: plan,
                        fileStore: fileStore,
                        audioSettings: audioSettings
                    )
                    isRecordingRotationLocked.withLock { $0 = true }
                    mutateStatus {
                        $0.recording = .recording
                        $0.recordedDuration = 0
                        $0.droppedFrames = 0
                    }
                    eventContinuation.yield(.recordingStarted)
                } catch let error as RecordingError {
                    mutateStatus { $0.recording = .idle }
                    eventContinuation.yield(.recordingFailed(error))
                } catch {
                    mutateStatus { $0.recording = .idle }
                    eventContinuation.yield(.recordingFailed(.writerSetupFailed(error.localizedDescription)))
                }
            }
        }
    }

    func stopRecording() {
        dataQueue.async { [self] in
            guard let recorder else { return }
            // Ownership of the coordinator transfers to the finishing task here:
            // the data queue drops its reference before the task takes over, so
            // no two contexts ever touch it at once.
            self.recorder = nil
            isRecordingRotationLocked.withLock { $0 = false }
            mutateStatus { $0.recording = .finishing }

            Task { [self] in
                let result = await recorder.finish()
                mutateStatus {
                    $0.recording = .idle
                    $0.recordedDuration = result.duration
                }
                if result.files.isEmpty {
                    eventContinuation.yield(.recordingFailed(.noFramesCaptured))
                } else {
                    eventContinuation.yield(.recordingFinished(result))
                }
            }
        }
    }

    /// Abandons an in-flight recording without saving, e.g. on a fatal
    /// interruption. The partial file is deleted rather than left unplayable.
    func cancelRecording() {
        dataQueue.async { [self] in
            recorder?.cancel()
            recorder = nil
            isRecordingRotationLocked.withLock { $0 = false }
            mutateStatus { $0.recording = .idle }
        }
    }

    // MARK: - Session configuration

    /// A camera and everything wired to it.
    private struct CameraNode {
        var device: AVCaptureDevice
        var input: AVCaptureDeviceInput
        var output: AVCaptureVideoDataOutput
        var dataConnection: AVCaptureConnection
        var previewConnection: AVCaptureConnection
        var lens: CameraLens?
    }

    private func configureSession() throws(CaptureError) {
        guard let previewLayers else {
            throw .configurationFailed("No preview layers were provided.")
        }
        guard let pair = deviceResolver.pair(preferring: activeSettings.preferredRearLens) else {
            throw .unsupportedDeviceCombination
        }

        try audioSessionController.activate()

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        // This app owns the audio session; letting AVFoundation reconfigure it
        // mid-recording is audible as a click in the track.
        session.automaticallyConfiguresApplicationAudioSession = false

        cameras[.front] = try addCamera(
            device: pair.front,
            source: .front,
            previewLayer: previewLayers.front,
            lens: nil
        )
        cameras[.rear] = try addCamera(
            device: pair.rear,
            source: .rear,
            previewLayer: previewLayers.rear,
            lens: pair.lens
        )

        try addAudio()

        let negotiated = try negotiateFormats()

        applyRotation()
        applyMirroring()

        let lensOptions = deviceResolver.lensOptions(from: deviceResolver.availablePairs())
        let rearDevice = pair.rear

        mutateStatus {
            $0.negotiated = negotiated
            $0.availableLenses = lensOptions
            $0.activeLens = pair.lens
            $0.isTorchAvailable = rearDevice.hasTorch
            $0.isTorchOn = rearDevice.torchMode != .off
            $0.exposureBiasRange = Self.exposureRange(for: rearDevice)
            $0.exposureBias = 0
        }
    }

    /// The device's exposure compensation range, clamped to something a slider
    /// can present.
    ///
    /// Guarded because `ClosedRange` traps on an inverted bound, and a device
    /// reporting equal or reversed limits — which some formats do briefly during
    /// reconfiguration — would otherwise crash the app rather than degrade.
    private static func exposureRange(for device: AVCaptureDevice) -> ClosedRange<Float> {
        let lower = device.minExposureTargetBias
        let upper = device.maxExposureTargetBias
        guard lower.isFinite, upper.isFinite, lower < upper else { return -2...2 }
        return lower...upper
    }

    private func addCamera(
        device: AVCaptureDevice,
        source: CameraSource,
        previewLayer: AVCaptureVideoPreviewLayer,
        lens: CameraLens?
    ) throws(CaptureError) -> CameraNode {
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw .cameraUnavailable(source)
        }

        guard session.canAddInput(input) else { throw .cameraUnavailable(source) }
        session.addInputWithNoConnections(input)

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ]
        // A late frame is worse than no frame: holding them would grow latency
        // and memory while the encoder is already behind.
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: dataQueue)

        guard session.canAddOutput(output) else {
            throw .configurationFailed("The \(source.rawValue) video output was rejected.")
        }
        session.addOutputWithNoConnections(output)

        guard let port = input.ports(
            for: .video,
            sourceDeviceType: device.deviceType,
            sourceDevicePosition: device.position
        ).first else {
            throw .configurationFailed("The \(source.rawValue) camera exposed no video port.")
        }

        let dataConnection = AVCaptureConnection(inputPorts: [port], output: output)
        guard session.canAddConnection(dataConnection) else {
            throw .configurationFailed("The \(source.rawValue) data connection was rejected.")
        }
        session.addConnection(dataConnection)

        let previewConnection = AVCaptureConnection(inputPort: port, videoPreviewLayer: previewLayer)
        guard session.canAddConnection(previewConnection) else {
            throw .configurationFailed("The \(source.rawValue) preview connection was rejected.")
        }
        session.addConnection(previewConnection)

        outputSources.withLock { $0[ObjectIdentifier(output)] = source }

        return CameraNode(
            device: device,
            input: input,
            output: output,
            dataConnection: dataConnection,
            previewConnection: previewConnection,
            lens: lens
        )
    }

    private func addAudio() throws(CaptureError) {
        guard let microphone = AVCaptureDevice.default(for: .audio) else {
            throw .audioSessionFailed("No microphone is available.")
        }

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: microphone)
        } catch {
            throw .audioSessionFailed(error.localizedDescription)
        }

        guard session.canAddInput(input) else {
            throw .audioSessionFailed("The microphone input was rejected.")
        }
        session.addInputWithNoConnections(input)
        audioInput = input

        audioOutput.setSampleBufferDelegate(self, queue: dataQueue)
        guard session.canAddOutput(audioOutput) else {
            throw .audioSessionFailed("The audio output was rejected.")
        }
        session.addOutputWithNoConnections(audioOutput)

        guard let port = input.ports(
            for: .audio,
            sourceDeviceType: microphone.deviceType,
            sourceDevicePosition: microphone.position
        ).first else {
            throw .audioSessionFailed("The microphone exposed no audio port.")
        }

        let connection = AVCaptureConnection(inputPorts: [port], output: audioOutput)
        guard session.canAddConnection(connection) else {
            throw .audioSessionFailed("The audio connection was rejected.")
        }
        session.addConnection(connection)
        audioConnection = connection
    }

    // MARK: - Format negotiation

    /// Walks the downgrade ladder until the session's hardware cost fits.
    ///
    /// `hardwareCost` is only meaningful once the graph is wired and formats are
    /// applied, so this has to be a search rather than a calculation — it runs
    /// inside the caller's `beginConfiguration()` block.
    private func negotiateFormats() throws(CaptureError) -> NegotiatedConfiguration {
        guard let front = cameras[.front], let rear = cameras[.rear] else {
            throw .configurationFailed("Cameras were not configured.")
        }

        let primarySource = activeLayout.dominantSource
        let requested = activeSettings.quality
        let candidates = CapturePlanLadder.candidates(
            quality: requested,
            frameRate: activeSettings.frameRate
        )

        let frontFormats = front.device.formatDescriptors
        let rearFormats = rear.device.formatDescriptors

        guard MultiCamFormatSelector.hasAnyUsableFormat(frontFormats),
              MultiCamFormatSelector.hasAnyUsableFormat(rearFormats)
        else { throw .noCompatibleFormat }

        var lastCost: Float = .greatestFiniteMagnitude

        for candidate in candidates {
            let frontQuality = primarySource == .front ? candidate.primaryQuality : candidate.secondaryQuality
            let rearQuality = primarySource == .rear ? candidate.primaryQuality : candidate.secondaryQuality

            guard let frontFormat = MultiCamFormatSelector.selectFormat(
                from: frontFormats,
                quality: frontQuality,
                frameRate: candidate.frameRate
            ), let rearFormat = MultiCamFormatSelector.selectFormat(
                from: rearFormats,
                quality: rearQuality,
                frameRate: candidate.frameRate
            ) else { continue }

            applyFormat(frontFormat, to: front.device)
            applyFormat(rearFormat, to: rear.device)
            applyFrameRate(candidate.frameRate, to: [front.input, rear.input])

            let cost = session.hardwareCost
            let pressure = session.systemPressureCost
            lastCost = cost

            guard cost <= 1.0, pressure <= 1.0 else { continue }

            let grantedQuality = MultiCamFormatSelector.effectiveQuality(
                for: primarySource == .front ? frontFormat : rearFormat
            )
            let negotiated = NegotiatedConfiguration(
                quality: grantedQuality,
                frameRate: candidate.frameRate.rawValue,
                frontDimensions: CGSize(width: frontFormat.width, height: frontFormat.height),
                rearDimensions: CGSize(width: rearFormat.width, height: rearFormat.height),
                mergedDimensions: RecordingPlan.make(
                    quality: grantedQuality,
                    frameRate: candidate.frameRate,
                    codec: activeSettings.codec,
                    rotationAngle: rotationAngle,
                    saveIndividualStreams: false
                ).outputSize,
                hardwareCost: cost,
                systemPressureCost: pressure,
                wasDowngraded: !candidate.matchesRequest(
                    quality: requested,
                    frameRate: activeSettings.frameRate
                ),
                requestedQuality: requested
            )

            Log.capture.info(
                """
                Negotiated \(grantedQuality.displayName, privacy: .public) @\(candidate.frameRate.rawValue) — \
                front \(frontFormat.width)×\(frontFormat.height), rear \(rearFormat.width)×\(rearFormat.height), \
                hardwareCost \(cost, format: .fixed(precision: 3)), pressure \(pressure, format: .fixed(precision: 3))
                """
            )
            return negotiated
        }

        throw .hardwareCostExceeded(lastCost)
    }

    private func applyFormat(_ descriptor: FormatDescriptor, to device: AVCaptureDevice) {
        guard device.formats.indices.contains(descriptor.index) else { return }
        configure(device) { $0.activeFormat = $0.formats[descriptor.index] }
    }

    /// Caps the frame rate at the *input*, which is the lever Apple documents
    /// for reducing `hardwareCost` in a MultiCam session.
    ///
    /// Setting `activeVideoMinFrameDuration` on the device instead is rejected
    /// for some MultiCam formats, and does not feed into the cost calculation
    /// the same way. The override requires the device to be locked.
    private func applyFrameRate(_ frameRate: CaptureFrameRate, to inputs: [AVCaptureDeviceInput]) {
        let duration = CMTime(value: 1, timescale: CMTimeScale(frameRate.rawValue))
        for input in inputs {
            configure(input.device) { _ in
                input.videoMinFrameDurationOverride = duration
            }
        }
    }

    private func reconfigureFormats() {
        guard isConfigured else { return }
        session.beginConfiguration()
        do {
            let negotiated = try negotiateFormats()
            session.commitConfiguration()
            mutateStatus { $0.negotiated = negotiated }
            if negotiated.wasDowngraded {
                eventContinuation.yield(
                    .configurationDowngraded(
                        requested: negotiated.requestedQuality,
                        granted: negotiated.quality
                    )
                )
            }
        } catch {
            session.commitConfiguration()
            Log.capture.error("Could not reconfigure formats: \(error.localizedDescription, privacy: .public)")
            eventContinuation.yield(.captureFailed(error))
        }
    }

    // MARK: - Lens switching

    private func swapRearCamera(to device: AVCaptureDevice, lens: CameraLens) throws(CaptureError) {
        guard let existing = cameras[.rear], let previewLayers else {
            throw .configurationFailed("The rear camera is not configured.")
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        session.removeConnection(existing.dataConnection)
        session.removeConnection(existing.previewConnection)
        session.removeOutput(existing.output)
        session.removeInput(existing.input)
        outputSources.withLock { $0[ObjectIdentifier(existing.output)] = nil }
        cameras[.rear] = nil

        do {
            cameras[.rear] = try addCamera(
                device: device,
                source: .rear,
                previewLayer: previewLayers.rear,
                lens: lens
            )
        } catch {
            // Put the previous camera back rather than leaving a dead preview.
            cameras[.rear] = try addCamera(
                device: existing.device,
                source: .rear,
                previewLayer: previewLayers.rear,
                lens: existing.lens
            )
            _ = try? negotiateFormats()
            applyRotation()
            applyMirroring()
            throw error
        }

        let negotiated = try negotiateFormats()
        applyRotation()
        applyMirroring()

        let rearDevice = device
        mutateStatus {
            $0.negotiated = negotiated
            $0.isTorchAvailable = rearDevice.hasTorch
            $0.isTorchOn = rearDevice.torchMode != .off
        }
    }

    // MARK: - Connection attributes

    private func applyRotation() {
        let angle = rotationAngle
        let lockCapture = isRecordingRotationLocked.withLock { $0 }

        for node in cameras.values {
            if node.previewConnection.isVideoRotationAngleSupported(angle) {
                node.previewConnection.videoRotationAngle = angle
            }
            // While recording, the capture connection keeps the angle it started
            // with: changing it would change the buffer dimensions mid-file.
            guard !lockCapture else { continue }
            if node.dataConnection.isVideoRotationAngleSupported(angle) {
                node.dataConnection.videoRotationAngle = angle
            }
        }
    }

    private func applyMirroring() {
        guard let front = cameras[.front] else { return }
        let mirrored = activeSettings.mirrorFrontCamera

        for connection in [front.dataConnection, front.previewConnection] {
            connection.automaticallyAdjustsVideoMirroring = false
            if connection.isVideoMirroringSupported {
                connection.isVideoMirrored = mirrored
            }
        }
    }

    /// Runs a configuration block inside a device lock.
    private func configure(_ device: AVCaptureDevice, _ body: (AVCaptureDevice) -> Void) {
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            body(device)
        } catch {
            Log.capture.error(
                "Could not lock \(device.localizedName, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    // MARK: - Session notifications

    private func startObservingSession() {
        observers = NotificationObserverBag(
            observing: [
                AVCaptureSession.runtimeErrorNotification,
                AVCaptureSession.wasInterruptedNotification,
                AVCaptureSession.interruptionEndedNotification,
            ]
        ) { [weak self] notification in
            // The notification itself is not `Sendable`, so everything needed is
            // extracted here, on the posting thread, before hopping queues.
            guard let self else { return }
            let name = notification.name
            let reasonValue = (notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int)
            let errorMessage = (notification.userInfo?[AVCaptureSessionErrorKey] as? NSError)?
                .localizedDescription

            self.sessionQueue.async {
                self.handleSessionNotification(
                    name: name,
                    interruptionReason: reasonValue,
                    errorMessage: errorMessage
                )
            }
        }
    }

    private func handleSessionNotification(
        name: Notification.Name,
        interruptionReason: Int?,
        errorMessage: String?
    ) {
        switch name {
        case AVCaptureSession.runtimeErrorNotification:
            let message = errorMessage ?? "Unknown capture error"
            Log.capture.error("Runtime error: \(message, privacy: .public)")
            mutateStatus { $0.phase = .failed(.runtimeError(message)) }
            cancelRecording()
            eventContinuation.yield(.captureFailed(.runtimeError(message)))

        case AVCaptureSession.wasInterruptedNotification:
            let interruption = CaptureInterruption(reasonValue: interruptionReason)
            Log.capture.notice("Interrupted: \(interruption.rawValue, privacy: .public)")
            mutateStatus { $0.phase = .interrupted(interruption) }
            // An in-flight recording is *finished*, not discarded — losing
            // footage to an incoming call would be far worse than ending the
            // take a second early. `stopRecording` no-ops when idle.
            stopRecording()
            eventContinuation.yield(.interrupted(interruption))

        case AVCaptureSession.interruptionEndedNotification:
            Log.capture.notice("Interruption ended")
            mutateStatus { $0.phase = session.isRunning ? .running : .idle }
            eventContinuation.yield(.interruptionEnded)

        default:
            break
        }
    }

    // MARK: - Status plumbing

    private func mutateStatus(_ body: (inout CaptureStatus) -> Void) {
        let updated = statusStorage.withLock { status -> CaptureStatus in
            body(&status)
            return status
        }
        statusContinuation.yield(updated)
    }

    private func fail(with error: CaptureError) {
        Log.capture.error("Capture failed: \(error.localizedDescription, privacy: .public)")
        mutateStatus { $0.phase = .failed(error) }
        eventContinuation.yield(.captureFailed(error))
    }
}

// MARK: - Sample buffer delegates

extension CaptureEngine: AVCaptureVideoDataOutputSampleBufferDelegate,
                         AVCaptureAudioDataOutputSampleBufferDelegate {

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        // Always on `dataQueue` — both video outputs and the audio output were
        // given the same queue precisely so this method never needs a lock.
        guard let recorder else { return }

        if output === audioOutput {
            recorder.handle(audioSampleBuffer: sampleBuffer)
            return
        }

        guard let source = source(of: output) else { return }
        recorder.handle(videoSampleBuffer: sampleBuffer, from: source)

        publishRecordingProgress(from: recorder)
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didDrop sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard recorder != nil else { return }
        mutateStatus { $0.droppedFrames += 1 }
    }

    /// Which camera an output belongs to.
    private func source(of output: AVCaptureOutput) -> CameraSource? {
        outputSources.withLock { $0[ObjectIdentifier(output)] }
    }

    /// Pushes the recorded duration to the UI at about 10 Hz.
    ///
    /// Publishing every frame would wake the main actor 30–60 times a second to
    /// redraw a label that only changes once a second.
    private func publishRecordingProgress(from recorder: RecordingCoordinator) {
        let duration = recorder.duration
        let previous = statusStorage.withLock { $0.recordedDuration }
        guard duration - previous >= 0.1 else { return }

        let dropped = recorder.droppedFrames
        mutateStatus {
            $0.recordedDuration = duration
            $0.droppedFrames = max($0.droppedFrames, dropped)
        }
    }
}

private extension CaptureInterruption {
    init(reasonValue: Int?) {
        guard let reasonValue,
              let reason = AVCaptureSession.InterruptionReason(rawValue: reasonValue)
        else {
            self = .unknown
            return
        }

        switch reason {
        case .audioDeviceInUseByAnotherClient: self = .audioInUseByAnotherClient
        case .videoDeviceInUseByAnotherClient: self = .videoDeviceInUseByAnotherClient
        case .videoDeviceNotAvailableInBackground: self = .videoDeviceNotAvailableInBackground
        case .videoDeviceNotAvailableWithMultipleForegroundApps:
            self = .videoDeviceNotAvailableWithMultipleForegroundApps
        case .videoDeviceNotAvailableDueToSystemPressure:
            self = .videoDeviceNotAvailableDueToSystemPressure
        case .sensitiveContentMitigationActivated:
            self = .sensitiveContentMitigationActivated
        @unknown default: self = .unknown
        }
    }
}
