import AVFoundation
import Foundation

/// Owns the `AVAudioSession` for the whole app.
///
/// `AVCaptureSession.automaticallyConfiguresApplicationAudioSession` is switched
/// off in ``CaptureEngine`` so that this type has sole control. AVFoundation's
/// automatic configuration picks a category suited to a single-camera capture and
/// will happily reconfigure mid-recording, which shows up as a click in the audio
/// track — exactly the artefact this app must not have.
///
/// Not `@MainActor`: activating an audio session can block for tens of
/// milliseconds, so it is always called from the capture queue.
final class AudioSessionController: @unchecked Sendable {

    /// Bluetooth HFP is deliberately *not* enabled. Routing the mic over HFP
    /// drops the capture to 8 kHz mono, which is a far worse trade than losing
    /// the convenience of a wireless mic.
    private let options: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowAirPlay]

    private let session = AVAudioSession.sharedInstance()

    /// Sample rate requested from the hardware. 48 kHz matches what the video
    /// pipeline and AAC encoder want, so no resampling happens anywhere.
    private let preferredSampleRate: Double = 48_000

    /// A small buffer keeps latency low without risking dropouts while the
    /// encoder is busy with two 4K video streams.
    private let preferredIOBufferDuration: TimeInterval = 0.005

    /// Puts the session into video-recording mode and activates it.
    ///
    /// - Throws: ``CaptureError/audioSessionFailed(_:)`` if the system refuses.
    func activate() throws(CaptureError) {
        do {
            try session.setCategory(.playAndRecord, mode: .videoRecording, options: options)
            try session.setPreferredSampleRate(preferredSampleRate)
            try session.setPreferredIOBufferDuration(preferredIOBufferDuration)
            try session.setActive(true, options: [])

            Log.services.info(
                "Audio session active — rate \(self.session.sampleRate, format: .fixed(precision: 0))Hz, buffer \(self.session.ioBufferDuration * 1000, format: .fixed(precision: 1))ms, inputs \(self.session.inputNumberOfChannels)"
            )
        } catch {
            throw .audioSessionFailed(error.localizedDescription)
        }
    }

    /// Releases the session so other apps regain audio.
    ///
    /// `notifyOthersOnDeactivation` is what lets a paused music app resume.
    func deactivate() {
        do {
            try session.setActive(false, options: [.notifyOthersOnDeactivation])
        } catch {
            // Deactivation failing is not worth surfacing — it happens routinely
            // when another process grabbed the session first, and there is
            // nothing the user could do about it.
            Log.services.debug("Audio session deactivation: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The audio format actually in use, for logging and writer configuration.
    var currentSampleRate: Double { session.sampleRate }

    /// Whether an external microphone (wired or USB-C) is providing input.
    var isUsingExternalInput: Bool {
        session.currentRoute.inputs.contains { input in
            input.portType != .builtInMic
        }
    }
}
