import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

/// Drives one recording: owns the writers, composes frames, and reports the
/// result.
///
/// Lives entirely on the video data output queue for its recording life, which
/// is what lets it hold plain mutable state without locks on the hottest path in
/// the app. When the recording stops, the data queue drops its reference and
/// ownership transfers wholesale to the task running ``finish()`` — the two
/// never overlap, which is the invariant behind the `@unchecked` conformance.
///
/// ### Frame pacing
///
/// The two cameras deliver independently. Rather than trying to pair frames by
/// timestamp — which stalls whenever one camera hiccups — the *dominant* camera
/// drives composition and the other camera's most recent frame is reused. The
/// output therefore has a steady cadence tied to one clock, and a stutter on the
/// small window never becomes a stutter in the file.
final class RecordingCoordinator: @unchecked Sendable {

    let request: RecordingRequest
    let plan: RecordingPlan

    private let compositor: FrameCompositor
    private var firstFrameTime: CMTime?
    private let fileStore: RecordingFileStore
    private let audioSettings: AudioWriterSettings

    private var channels: [RecordingChannelKind: AssetWriterChannel] = [:]

    /// Per-camera channels the user asked for that have not seen a frame yet.
    ///
    /// They are created lazily because their encoded size must match the buffers
    /// the camera actually delivers — which depends on the negotiated format
    /// *and* the rotation the capture connection applies. Reading it off the
    /// first sample is exact; deriving it would be a second implementation of
    /// AVFoundation's rotation rules, waiting to disagree.
    private var pendingRawChannels: Set<RecordingChannelKind> = []

    /// Most recent frame from each camera, held so the non-dominant one can be
    /// reused between its own deliveries.
    private var latestBuffers: [CameraSource: CVPixelBuffer] = [:]

    /// Composition geometry, refreshed whenever the user changes layout. Layout
    /// changes take effect on the next frame, deliberately — switching layout
    /// mid-take is a feature, not a hazard, because the output *size* never
    /// changes.
    private var layout: LayoutConfiguration

    private(set) var droppedFrames = 0
    private var isFinished = false

    /// Camera whose frames trigger composition.
    private var dominantSource: CameraSource { layout.dominantSource }

    init(
        request: RecordingRequest,
        plan: RecordingPlan,
        fileStore: RecordingFileStore,
        audioSettings: AudioWriterSettings
    ) throws(RecordingError) {
        self.request = request
        self.plan = plan
        self.layout = request.layout
        self.fileStore = fileStore
        self.audioSettings = audioSettings

        guard let compositor = FrameCompositor(outputSize: plan.outputSize) else {
            throw .writerSetupFailed("The video compositor could not be created.")
        }
        self.compositor = compositor

        // The composed channel is created up front: its size is the whole point
        // of the plan, and failing here means the recording never starts rather
        // than dying a frame later with a half-written file.
        channels[.merged] = try AssetWriterChannel(
            kind: .merged,
            url: fileStore.url(for: .merged, startedAt: request.startedAt),
            dimensions: plan.outputSize,
            codec: plan.codec,
            bitRate: plan.mergedBitRate,
            frameRate: plan.frameRate,
            usesPixelBufferAdaptor: true,
            audioSettings: audioSettings.values
        )

        pendingRawChannels = Set(plan.channels.filter { $0 != .merged })

        Log.recording.info(
            "Recording started — \(Int(plan.outputSize.width))×\(Int(plan.outputSize.height)) @\(plan.frameRate), channels: \(plan.channels.map(\.rawValue).joined(separator: ","), privacy: .public)"
        )
    }

    // MARK: - State

    /// Recorded length, taken from the composed file's written timestamps.
    var duration: TimeInterval {
        channels[.merged]?.duration ?? 0
    }

    /// Swaps the composition. Safe at any point during a recording.
    func update(layout: LayoutConfiguration) {
        self.layout = layout
    }

    // MARK: - Frame intake

    /// Handles a video sample from one camera.
    func handle(videoSampleBuffer: CMSampleBuffer, from source: CameraSource) {
        guard !isFinished else { return }

        // The untouched per-camera file, when the user asked for one, gets the
        // sample verbatim — no compositing, no extra copy.
        let rawKind: RecordingChannelKind = source == .front ? .front : .rear
        if pendingRawChannels.contains(rawKind) {
            createRawChannel(rawKind, matching: videoSampleBuffer)
        }
        channels[rawKind]?.append(videoSampleBuffer: videoSampleBuffer)

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(videoSampleBuffer) else { return }
        latestBuffers[source] = pixelBuffer

        guard source == dominantSource else { return }
        composeAndAppend(at: CMSampleBufferGetPresentationTimeStamp(videoSampleBuffer))
    }

    /// Handles an audio sample, which every channel shares.
    ///
    /// One microphone feeds every file. Per-camera beamforming is possible on
    /// this hardware but would give the two individual files different audio
    /// from the merged one, which is worse than useless when the whole point of
    /// the individual files is to re-edit against the merged take.
    func handle(audioSampleBuffer: CMSampleBuffer) {
        guard !isFinished else { return }
        for channel in channels.values {
            channel.append(audioSampleBuffer: audioSampleBuffer)
        }
    }

    /// Builds a per-camera channel sized to the frames that camera is actually
    /// delivering.
    ///
    /// A failure here is not fatal: the merged recording — the one the user is
    /// watching being made — carries on, and the missing individual file is
    /// reported by its simple absence from the result.
    private func createRawChannel(_ kind: RecordingChannelKind, matching sampleBuffer: CMSampleBuffer) {
        pendingRawChannels.remove(kind)

        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) else { return }
        let dimensions = CMVideoFormatDescriptionGetDimensions(formatDescription)
        guard dimensions.width > 0, dimensions.height > 0 else { return }

        do {
            channels[kind] = try AssetWriterChannel(
                kind: kind,
                url: fileStore.url(for: kind, startedAt: request.startedAt),
                dimensions: CGSize(width: CGFloat(dimensions.width), height: CGFloat(dimensions.height)),
                codec: plan.codec,
                bitRate: plan.streamBitRate,
                frameRate: plan.frameRate,
                usesPixelBufferAdaptor: false,
                audioSettings: audioSettings.values
            )
            Log.recording.info(
                "Individual \(kind.rawValue, privacy: .public) stream: \(dimensions.width)×\(dimensions.height)"
            )
        } catch {
            Log.recording.error(
                "Could not start the \(kind.rawValue, privacy: .public) stream: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    private func composeAndAppend(at time: CMTime) {
        guard time.isValid, let merged = channels[.merged] else { return }
        guard let pool = merged.pixelBufferPool else {
            droppedFrames += 1
            return
        }

        var output: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &output) == kCVReturnSuccess,
              let destination = output
        else {
            // The pool is exhausted, which means the encoder is behind. Skipping
            // this frame lets it catch up; blocking here would back pressure all
            // the way into the capture pipeline and drop frames anyway.
            droppedFrames += 1
            return
        }

        let state = Log.signposter.beginInterval("composeFrame")
        let solution = LayoutSolver.solve(layout, containerAspect: plan.containerAspect)
        if firstFrameTime == nil { firstFrameTime = time }
        let elapsed = CMTimeSubtract(time, firstFrameTime ?? time).seconds
        compositor.compose(buffers: latestBuffers, solution: solution, showsGluco: layout.showsGluco,
                           waveTime: layout.animatesGluco ? elapsed : nil, placement: layout.glucoPlacement, into: destination)
        Log.signposter.endInterval("composeFrame", state)

        merged.append(pixelBuffer: destination, at: time)
    }

    // MARK: - Completion

    /// Finalizes every file.
    ///
    /// Channels are finished sequentially rather than concurrently: they compete
    /// for the same disk, and a serial flush measurably beats a parallel one at
    /// 4K while making failures far easier to reason about.
    func finish() async -> RecordingResult {
        isFinished = true
        latestBuffers.removeAll()

        var files: [RecordedFile] = []
        // Deterministic order so the merged file is always saved to Photos first.
        for kind in RecordingChannelKind.allCases {
            guard let channel = channels[kind] else { continue }
            if let file = await channel.finish() {
                files.append(file)
            }
        }

        let result = RecordingResult(
            startedAt: request.startedAt,
            duration: duration,
            files: files
        )
        channels.removeAll()

        if droppedFrames > 0 {
            Log.recording.notice("Recording finished with \(self.droppedFrames) dropped frames")
        }
        return result
    }

    /// Abandons the recording and deletes any partial files.
    func cancel() {
        isFinished = true
        latestBuffers.removeAll()
        for channel in channels.values {
            channel.cancel()
        }
        channels.removeAll()
    }
}
