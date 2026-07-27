import Foundation

/// Carries AVFoundation's recommended audio writer settings between queues.
///
/// `AVCaptureAudioDataOutput.recommendedAudioSettingsForAssetWriter(writingTo:)`
/// returns a heterogeneous `[String: Any]` — the sample rate, channel count and
/// a packed `AudioChannelLayout` blob — which is not `Sendable` and so cannot
/// cross from the session queue to the data queue on its own.
///
/// Using the recommended settings rather than hand-written ones matters: they
/// are derived from the audio session's *actual* negotiated route, so the writer
/// never has to resample. Hardcoding 48 kHz stereo would silently insert a
/// converter the moment a headset changed the route.
///
/// The invariant behind the `@unchecked` conformance is ownership, not luck: the
/// dictionary is produced once, never mutated, and only read while building the
/// asset writer inputs.
struct AudioWriterSettings: @unchecked Sendable {
    let values: [String: Any]?

    init(values: [String: Any]?) {
        self.values = values
    }

    /// No audio track.
    static let none = AudioWriterSettings(values: nil)
}
