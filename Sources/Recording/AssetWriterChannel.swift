import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Writes one video file.
///
/// A recording produces up to three of these — the composed frame plus, if the
/// user asked for them, each camera's untouched stream. They are deliberately
/// independent: each anchors its own session at its own first video sample, so a
/// problem with one file cannot desynchronise or truncate another.
///
/// Confined to the video data output queue for its whole appending life, then
/// handed to a single task for ``finish()``. `AVAssetWriter` is documented as
/// safe to use from one context at a time, and that is the guarantee relied on —
/// the `@unchecked` conformance describes that hand-off, it does not paper over
/// concurrent access.
final class AssetWriterChannel: @unchecked Sendable {

    let kind: RecordingChannelKind
    let url: URL

    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor?

    /// Presentation timestamp of the first video sample; the session anchor.
    private var startTime: CMTime?
    /// Presentation timestamp of the most recent video sample, for duration.
    private var lastVideoTime: CMTime?
    private var hasFailed = false
    private var appendedVideoFrames = 0

    /// Buffers the writer's pool hands out for composed frames.
    var pixelBufferPool: CVPixelBufferPool? { adaptor?.pixelBufferPool }

    /// Recorded duration so far, from written timestamps rather than a clock.
    var duration: TimeInterval {
        guard let startTime, let lastVideoTime else { return 0 }
        let delta = CMTimeSubtract(lastVideoTime, startTime)
        return delta.isValid && delta.isNumeric ? delta.seconds : 0
    }

    var hasWrittenFrames: Bool { appendedVideoFrames > 0 }

    /// Creates a writer and its inputs.
    ///
    /// - Parameters:
    ///   - dimensions: encoded frame size in pixels. Must already account for
    ///     rotation — the writer's transform is left as identity because buffers
    ///     arrive upright from the capture connection.
    ///   - usesPixelBufferAdaptor: `true` for the composed channel, which is fed
    ///     bare `CVPixelBuffer`s; `false` for raw channels fed `CMSampleBuffer`s.
    ///   - audioSettings: from `AVCaptureAudioDataOutput.recommendedAudioSettingsForAssetWriter`,
    ///     or `nil` to write no audio track.
    init(
        kind: RecordingChannelKind,
        url: URL,
        dimensions: CGSize,
        codec: VideoCodecPreference,
        bitRate: Int,
        frameRate: Int,
        usesPixelBufferAdaptor: Bool,
        audioSettings: [String: Any]?
    ) throws(RecordingError) {
        self.kind = kind
        self.url = url

        do {
            writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        } catch {
            throw .writerSetupFailed(error.localizedDescription)
        }

        // Lets the writer keep a playable file if the app is killed mid-recording.
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        writer.shouldOptimizeForNetworkUse = false

        videoInput = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: Self.videoSettings(
                dimensions: dimensions,
                codec: codec,
                bitRate: bitRate,
                frameRate: frameRate
            )
        )
        videoInput.expectsMediaDataInRealTime = true

        if usesPixelBufferAdaptor {
            adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: videoInput,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                    kCVPixelBufferWidthKey as String: Int(dimensions.width),
                    kCVPixelBufferHeightKey as String: Int(dimensions.height),
                    kCVPixelBufferMetalCompatibilityKey as String: true,
                    kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
                ]
            )
        } else {
            adaptor = nil
        }

        if let audioSettings {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            audioInput = input
        } else {
            audioInput = nil
        }

        guard writer.canAdd(videoInput) else {
            throw .writerSetupFailed("The video input was rejected for \(kind.rawValue).")
        }
        writer.add(videoInput)

        if let audioInput {
            guard writer.canAdd(audioInput) else {
                throw .writerSetupFailed("The audio input was rejected for \(kind.rawValue).")
            }
            writer.add(audioInput)
        }

        guard writer.startWriting() else {
            throw .writerSetupFailed(writer.error?.localizedDescription ?? "The writer refused to start.")
        }
    }

    // MARK: - Appending

    /// Appends a composed frame. Only valid on a channel built with an adaptor.
    func append(pixelBuffer: CVPixelBuffer, at time: CMTime) {
        guard !hasFailed, let adaptor, time.isNumeric else { return }
        // Independent camera callbacks can arrive out of timestamp order at a cut.
        if let lastVideoTime, CMTimeCompare(time, lastVideoTime) <= 0 { return }
        beginSessionIfNeeded(at: time)

        guard videoInput.isReadyForMoreMediaData else {
            // The encoder is behind. Dropping is the right answer: queueing would
            // grow memory without bound and the frame would be stale anyway.
            return
        }
        if adaptor.append(pixelBuffer, withPresentationTime: time) {
            appendedVideoFrames += 1
            lastVideoTime = time
        } else {
            recordFailure(context: "pixel buffer append")
        }
    }

    /// Appends an untouched capture sample. Used by the raw per-camera channels.
    func append(videoSampleBuffer: CMSampleBuffer) {
        guard !hasFailed, adaptor == nil else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(videoSampleBuffer)
        guard time.isValid else { return }

        beginSessionIfNeeded(at: time)
        guard videoInput.isReadyForMoreMediaData else { return }

        if videoInput.append(videoSampleBuffer) {
            appendedVideoFrames += 1
            lastVideoTime = time
        } else {
            recordFailure(context: "video sample append")
        }
    }

    /// Appends an audio sample.
    ///
    /// Audio arriving before the first video frame is discarded rather than
    /// written: anchoring the session on audio would offset every video frame by
    /// however long the first camera frame took to arrive, which is exactly the
    /// lip-sync error this design exists to avoid.
    func append(audioSampleBuffer: CMSampleBuffer) {
        guard !hasFailed, let audioInput, startTime != nil else { return }
        guard audioInput.isReadyForMoreMediaData else { return }

        if !audioInput.append(audioSampleBuffer) {
            recordFailure(context: "audio sample append")
        }
    }

    // MARK: - Finishing

    /// Finalizes the file.
    ///
    /// - Returns: the written file, or `nil` if nothing usable was produced.
    func finish() async -> RecordedFile? {
        guard !hasFailed else {
            cancel()
            return nil
        }
        guard appendedVideoFrames > 0 else {
            Log.recording.notice("\(self.kind.rawValue, privacy: .public): no frames written, discarding")
            cancel()
            return nil
        }

        videoInput.markAsFinished()
        audioInput?.markAsFinished()

        if let lastVideoTime {
            writer.endSession(atSourceTime: lastVideoTime)
        }

        await writer.finishWriting()

        guard writer.status == .completed else {
            Log.recording.error(
                "\(self.kind.rawValue, privacy: .public) failed to finish: \(self.writer.error?.localizedDescription ?? "unknown", privacy: .public)"
            )
            return nil
        }

        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        Log.recording.info(
            "\(self.kind.rawValue, privacy: .public) wrote \(self.appendedVideoFrames) frames, \(size) bytes"
        )
        return RecordedFile(kind: kind, url: url, byteCount: size)
    }

    /// Abandons the file and deletes it.
    func cancel() {
        if writer.status == .writing {
            writer.cancelWriting()
        }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Helpers

    private func beginSessionIfNeeded(at time: CMTime) {
        guard startTime == nil else { return }
        writer.startSession(atSourceTime: time)
        startTime = time
    }

    private func recordFailure(context: String) {
        hasFailed = true
        Log.recording.error(
            "\(self.kind.rawValue, privacy: .public) \(context, privacy: .public) failed: \(self.writer.error?.localizedDescription ?? "unknown", privacy: .public)"
        )
    }

    /// Encoder settings for one channel.
    ///
    /// Frame reordering is disabled: B-frames would buy a little compression at
    /// the cost of encoder latency and memory, and with two — sometimes three —
    /// simultaneous encode sessions running, latency is the scarcer resource.
    private static func videoSettings(
        dimensions: CGSize,
        codec: VideoCodecPreference,
        bitRate: Int,
        frameRate: Int
    ) -> [String: Any] {
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitRate,
            AVVideoExpectedSourceFrameRateKey: frameRate,
            AVVideoMaxKeyFrameIntervalKey: frameRate * 2,
            AVVideoAllowFrameReorderingKey: false,
        ]

        switch codec {
        case .hevc:
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main_AutoLevel as String
        case .h264:
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }

        return [
            AVVideoCodecKey: codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: Int(dimensions.width),
            AVVideoHeightKey: Int(dimensions.height),
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
    }
}
