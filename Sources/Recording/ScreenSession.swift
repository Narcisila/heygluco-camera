import AVFoundation
import Foundation
import UIKit
@preconcurrency import ScreenCaptureKit

enum ScreenStep: Equatable {
    case camera, choosing, closingCamera, preparing, ready, capturing, closingScreen, returning, restarting, exporting

    var message: String {
        switch self {
        case .camera: ""
        case .choosing: "Select the entire screen and enable the microphone."
        case .closingCamera, .preparing: "Preparing screen capture…"
        case .ready: "Swipe up and open your demo. Return here to resume the camera."
        case .capturing: "Recording screen and microphone"
        case .closingScreen: "Finishing screen capture…"
        case .returning, .restarting: "Resuming camera…"
        case .exporting: "Combining clips. Keep HeyGluco open."
        }
    }
}

// A late sample queued by iOS before the swipe must never enter the movie.
struct ScreenGate {
    private var cutoff: CMTime?
    mutating func start(at time: CMTime) { cutoff = time }
    mutating func stop() { cutoff = nil }
    func accepts(_ time: CMTime) -> Bool {
        guard let cutoff, time.isNumeric else { return false }
        return time >= cutoff
    }
}

// One instance per consent request. Only the serial delivery queue touches
// the encoder. No app UI or camera buffers enter this writer.
final class ScreenSink: NSObject, @unchecked Sendable {
    let queue = DispatchQueue(label: "ro.heygluco.screen.samples", autoreleaseFrequency: .workItem)
    let url: URL
    private var gate = ScreenGate()
    private var writer: AVAssetWriter?
    private var video: AVAssetWriterInput?
    private var voice: AVAssetWriterInput?
    private var first: CMTime?
    private var lastVideo: CMTime?
    private var lastVoice: CMTime?
    private var failed = false
    private let onFailure: @Sendable () -> Void

    init(url: URL, onFailure: @escaping @Sendable () -> Void) {
        self.url = url
        self.onFailure = onFailure
    }

    func begin() {
        let cutoff = CMClockGetTime(CMClockGetHostTimeClock())
        queue.async { [self] in
            gate.start(at: cutoff)
        }
    }

    private func open(_ image: CVPixelBuffer, at time: CMTime) throws {
        let file = try AVAssetWriter(outputURL: url, fileType: .mov)
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: CVPixelBufferGetWidth(image),
            AVVideoHeightKey: CVPixelBufferGetHeight(image)
        ])
        let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 48000, AVEncoderBitRateKey: 96000
        ])
        v.expectsMediaDataInRealTime = true
        a.expectsMediaDataInRealTime = true
        guard file.canAdd(v) else { throw CocoaError(.fileWriteUnknown) }
        file.add(v)
        guard file.canAdd(a) else { throw CocoaError(.fileWriteUnknown) }
        file.add(a)
        file.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        guard file.startWriting() else { throw CocoaError(.fileWriteUnknown) }
        file.startSession(atSourceTime: time)
        writer = file
        video = v
        voice = a
        first = time
    }

    private func receive(_ sample: CMSampleBuffer, microphone: Bool) {
        guard !failed, sample.isValid, CMSampleBufferDataIsReady(sample) else { return }
        let t = sample.presentationTimeStamp
        guard gate.accepts(t) else { return }
        do {
            if !microphone, let image = sample.imageBuffer {
                if writer == nil { try open(image, at: t) }
                guard let video, video.isReadyForMoreMediaData,
                      lastVideo.map({ t > $0 }) ?? true else { return }
                guard video.append(sample) else { throw CocoaError(.fileWriteUnknown) }
                lastVideo = t
            } else if microphone, let first, t >= first,
                      let voice, voice.isReadyForMoreMediaData,
                      lastVoice.map({ t > $0 }) ?? true {
                guard voice.append(sample) else { throw CocoaError(.fileWriteUnknown) }
                lastVoice = t
            }
        } catch {
            failed = true
            onFailure()
        }
    }

    func seal() { queue.async { [self] in gate.stop() } }

    func close() async -> URL? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                gate.stop()
                guard let writer, writer.status == .writing, lastVideo != nil else {
                    if writer?.status == .writing { writer?.cancelWriting() }
                    continuation.resume(returning: nil)
                    return
                }
                video?.markAsFinished()
                voice?.markAsFinished()
                writer.finishWriting { [self] in
                    continuation.resume(returning: self.writer?.status == .completed ? url : nil)
                }
            }
        }
    }
}

@available(iOS 27.0, *)
extension ScreenSink: SCStreamOutput {
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen || type == .microphone else { return }
        receive(sample, microphone: type == .microphone)
    }
}

@MainActor
protocol ScreenControl: AnyObject {
    func present()
    func prepare() async throws
    func begin()
    func seal()
    func finish() async -> URL?
}

// Read only on the main actor after the system observer callback.
@available(iOS 27.0, *)
private struct PickerSelection: @unchecked Sendable {
    let filter: SCContentFilter
}

@available(iOS 27.0, *)
@MainActor
final class ScreenSession: NSObject, ScreenControl, SCContentSharingPickerObserver, SCStreamDelegate {
    private let picker = SCContentSharingPicker.shared
    private var filter: SCContentFilter?
    private var stream: SCStream?
    private let sink: ScreenSink
    private var closed = false
    private let selected: @MainActor () -> Void
    private let ended: @MainActor (String?) -> Void

    init(url: URL, selected: @escaping @MainActor () -> Void,
         ended: @escaping @MainActor @Sendable (String?) -> Void) {
        self.selected = selected
        self.ended = ended
        sink = ScreenSink(url: url) {
            Task { @MainActor in ended("Screen encoder stopped. Check storage.") }
        }
    }

    func present() {
        var config = SCContentSharingPickerConfiguration()
        config.showsMicrophoneControl = true
        picker.defaultConfiguration = config
        picker.add(self)
        picker.isActive = true
        picker.present()
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker,
        didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        let choice = PickerSelection(filter: filter)
        Task { @MainActor [weak self] in
            guard let self, !closed else { return }
            let filter = choice.filter
            if self.filter != nil {
                if !filter.isMicrophoneEnabled { ended("Microphone disabled.") }
                return
            }
            guard filter.isMicrophoneEnabled else {
                ended("Enable Microphone in the iOS picker to record narration.")
                return
            }
            self.filter = filter
            selected()
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor [weak self] in self?.ended(nil) }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        let text = error.localizedDescription
        Task { @MainActor [weak self] in self?.ended(text) }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let text = error.localizedDescription
        Task { @MainActor [weak self] in self?.ended(text) }
    }

    func prepare() async throws {
        guard let filter, !closed else { throw CancellationError() }
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playAndRecord, mode: .videoRecording, options: [.defaultToSpeaker])
        try audio.setActive(true)
        let config = SCStreamConfiguration()
        config.capturesAudio = false
        if let bounds = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .compactMap({ $0.keyWindow?.bounds }).first, min(bounds.width, bounds.height) > 0 {
            let ratio = 1920 / max(bounds.width, bounds.height)
            config.width = Int((bounds.width * ratio / 2).rounded()) * 2
            config.height = Int((bounds.height * ratio / 2).rounded()) * 2
        }
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        self.stream = stream
        try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: sink.queue)
        try stream.addStreamOutput(sink, type: .microphone, sampleHandlerQueue: sink.queue)
        try await stream.startCapture()
        if closed {
            try? await stream.stopCapture()
            throw CancellationError()
        }
    }

    func begin() { sink.begin() }

    func seal() { sink.seal() }

    func finish() async -> URL? {
        guard !closed else { return nil }
        closed = true
        picker.remove(self)
        picker.isActive = false
        let sink = self.sink
        async let file = sink.close()
        if let stream { try? await stream.stopCapture() }
        stream = nil
        filter = nil
        return await file
    }
}
