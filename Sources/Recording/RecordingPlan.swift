import CoreGraphics
import Foundation

/// Everything about a recording that is decided once, before the first frame.
///
/// Pure and `Equatable` so the sizing and bit-rate policy can be unit tested
/// without a camera — this is where a silent mistake would produce a
/// wrongly-shaped or absurdly-large file.
struct RecordingPlan: Equatable, Sendable {

    /// Encoded size of the composed file, in pixels.
    var outputSize: CGSize
    var frameRate: Int
    var codec: VideoCodecPreference
    var mergedBitRate: Int
    var streamBitRate: Int
    var channels: [RecordingChannelKind]

    var includesIndividualStreams: Bool {
        channels.contains(.front) || channels.contains(.rear)
    }

    /// Combined bit rate of every file being written, for the storage estimate.
    var totalBitsPerSecond: Int {
        channels.reduce(0) { total, kind in
            total + (kind == .merged ? mergedBitRate : streamBitRate)
        }
    }

    /// Bytes a recording of this length will occupy, across all files.
    func estimatedBytes(forSeconds seconds: Double) -> Int64 {
        Int64((Double(totalBitsPerSecond) / 8 * seconds).rounded())
    }

    /// Builds a plan for the negotiated configuration.
    ///
    /// The output takes the conventional 16:9 shape for the current orientation
    /// rather than the phone's own ~19.5:9 screen aspect. The preview is
    /// letterboxed to match — see `CameraScreen` — so the framing stays exactly
    /// what the user lined up, while the file is a shape anything can play.
    ///
    /// - Parameter rotationAngle: clockwise degrees applied at the capture
    ///   connection. 90 or 270 mean the frame is portrait.
    static func make(
        quality: VideoQuality,
        frameRate: CaptureFrameRate,
        codec: VideoCodecPreference,
        rotationAngle: CGFloat,
        saveIndividualStreams: Bool
    ) -> RecordingPlan {
        let isPortrait = Self.isPortrait(rotationAngle: rotationAngle)
        let long = CGFloat(quality.longEdge)
        let short = CGFloat(quality.shortEdge)

        var channels: [RecordingChannelKind] = [.merged]
        if saveIndividualStreams {
            channels.append(contentsOf: [.front, .rear])
        }

        return RecordingPlan(
            outputSize: isPortrait
                ? CGSize(width: short, height: long)
                : CGSize(width: long, height: short),
            frameRate: frameRate.rawValue,
            codec: codec,
            mergedBitRate: quality.mergedBitRate,
            streamBitRate: quality.streamBitRate,
            channels: channels
        )
    }

    /// Whether a capture rotation angle produces a portrait frame.
    ///
    /// Angles are normalized first, so 450° behaves like 90° instead of falling
    /// through to the landscape branch.
    static func isPortrait(rotationAngle: CGFloat) -> Bool {
        let normalized = ((rotationAngle.truncatingRemainder(dividingBy: 360)) + 360)
            .truncatingRemainder(dividingBy: 360)
        return abs(normalized - 90) < 45 || abs(normalized - 270) < 45
    }

    /// The container aspect ratio (`width / height`) the preview must adopt for
    /// its framing to match this plan's output.
    var containerAspect: CGFloat {
        guard outputSize.height > 0 else { return 1 }
        return outputSize.width / outputSize.height
    }
}
