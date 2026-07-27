import AVFoundation
import CoreMedia
import Foundation

/// The properties of an `AVCaptureDevice.Format` that format selection cares about.
///
/// Extracting these into a plain value type is what makes ``MultiCamFormatSelector``
/// testable: `AVCaptureDevice.Format` cannot be constructed, so selection logic
/// written directly against it could only ever be exercised on real hardware —
/// which is precisely the code most likely to be wrong.
struct FormatDescriptor: Equatable, Sendable {
    /// Position in the owning device's `formats` array, used to map a chosen
    /// descriptor back to the real format object.
    var index: Int

    var width: Int
    var height: Int

    var minFrameRate: Double
    var maxFrameRate: Double

    /// Only formats reporting `true` may be used in a MultiCam session.
    var isMultiCamSupported: Bool

    /// Pixel-binned formats trade resolution for low-light sensitivity; at equal
    /// output dimensions the unbinned one is sharper.
    var isBinned: Bool

    /// The buffers' pixel format, e.g. `'420v'`.
    var mediaSubType: FourCharCode

    /// Long edge in pixels — the orientation-independent dimension to match on.
    var longEdge: Int { max(width, height) }

    /// Short edge in pixels.
    var shortEdge: Int { min(width, height) }

    /// Tolerance when matching a nominal frame rate against a reported range.
    ///
    /// Capture formats routinely report NTSC-derived rates — 23.976, 29.97,
    /// 59.94, all `n × 1000/1001` — and a format that tops out at 29.97 plainly
    /// does satisfy a request for "30". Half a frame is wide enough to absorb
    /// every such rate (the largest gap is 0.06, at 59.94) and far narrower than
    /// the distance between any two rates this app offers.
    static let frameRateTolerance: Double = 0.5

    /// Whether the format can deliver the requested frame rate.
    func supports(frameRate: Double) -> Bool {
        frameRate <= maxFrameRate + Self.frameRateTolerance
            && frameRate >= minFrameRate - Self.frameRateTolerance
    }

    /// 8-bit bi-planar YCbCr, the two formats the compositor is built around.
    ///
    /// 10-bit HDR formats (`'x420'`) are excluded deliberately: composing two
    /// independently tone-mapped HDR streams into one frame needs a colour
    /// pipeline this app does not have, and would silently produce a washed-out
    /// recording rather than an error.
    var isSupportedPixelFormat: Bool {
        mediaSubType == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            || mediaSubType == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    }
}

extension FormatDescriptor {
    /// Builds a descriptor from a real capture format.
    init(format: AVCaptureDevice.Format, index: Int) {
        let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let rates = format.videoSupportedFrameRateRanges

        self.index = index
        self.width = Int(dimensions.width)
        self.height = Int(dimensions.height)
        self.minFrameRate = rates.map(\.minFrameRate).min() ?? 0
        self.maxFrameRate = rates.map(\.maxFrameRate).max() ?? 0
        self.isMultiCamSupported = format.isMultiCamSupported
        self.isBinned = format.isVideoBinned
        self.mediaSubType = CMFormatDescriptionGetMediaSubType(format.formatDescription)
    }
}

extension AVCaptureDevice {
    /// Every format this device offers, as plain values.
    var formatDescriptors: [FormatDescriptor] {
        formats.enumerated().map { FormatDescriptor(format: $1, index: $0) }
    }
}
