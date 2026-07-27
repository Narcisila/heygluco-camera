import Foundation

/// Picks the best `AVCaptureDevice.Format` for a requested quality and frame rate.
///
/// Written entirely against ``FormatDescriptor`` so the whole policy is unit
/// testable against synthetic device format lists — the alternative is logic
/// that can only be exercised by pointing a phone at something.
enum MultiCamFormatSelector {

    /// Chooses a format for one camera.
    ///
    /// - Parameters:
    ///   - formats: every format the device offers.
    ///   - quality: the resolution being aimed for.
    ///   - frameRate: the frame rate that must be achievable.
    /// - Returns: the best match, or `nil` if the device has no MultiCam format
    ///   that can sustain the frame rate at all.
    ///
    /// ### Ranking
    ///
    /// Candidates are filtered to MultiCam-capable, 8-bit bi-planar formats that
    /// support the frame rate, then ranked by:
    ///
    /// 1. how close the long edge is to the target, preferring **not to exceed**
    ///    it — an oversized format burns hardware budget for pixels that get
    ///    scaled away;
    /// 2. unbinned over binned at equal dimensions;
    /// 3. lower maximum frame rate, since a format capable of far more than is
    ///    being asked for usually costs more.
    static func selectFormat(
        from formats: [FormatDescriptor],
        quality: VideoQuality,
        frameRate: CaptureFrameRate
    ) -> FormatDescriptor? {
        let targetRate = Double(frameRate.rawValue)

        let usable = formats.filter { format in
            format.isMultiCamSupported
                && format.isSupportedPixelFormat
                && format.supports(frameRate: targetRate)
        }
        guard !usable.isEmpty else { return nil }

        let target = quality.longEdge

        // Formats at or below the target, largest first — the preferred group.
        let atOrBelow = usable
            .filter { $0.longEdge <= target }
            .sorted { lhs, rhs in
                if lhs.longEdge != rhs.longEdge { return lhs.longEdge > rhs.longEdge }
                return isBetterAtEqualSize(lhs, rhs)
            }
        if let best = atOrBelow.first { return best }

        // Nothing small enough: take the smallest format above the target rather
        // than failing outright, so a device with only high-resolution MultiCam
        // formats still records.
        return usable
            .filter { $0.longEdge > target }
            .sorted { lhs, rhs in
                if lhs.longEdge != rhs.longEdge { return lhs.longEdge < rhs.longEdge }
                return isBetterAtEqualSize(lhs, rhs)
            }
            .first
    }

    /// Tie-break between two formats of the same output size.
    private static func isBetterAtEqualSize(_ lhs: FormatDescriptor, _ rhs: FormatDescriptor) -> Bool {
        if lhs.isBinned != rhs.isBinned { return !lhs.isBinned }
        if lhs.maxFrameRate != rhs.maxFrameRate { return lhs.maxFrameRate < rhs.maxFrameRate }
        return lhs.index < rhs.index
    }

    /// The quality band a chosen format actually lands in, for reporting back to
    /// the user.
    ///
    /// Rounds to the nearest standard rung rather than the nearest *lower* one,
    /// so a 1440p format is described as "1080p" rather than being silently
    /// counted as 4K.
    static func effectiveQuality(for format: FormatDescriptor) -> VideoQuality {
        let edge = format.longEdge
        return VideoQuality.allCases.min { lhs, rhs in
            abs(lhs.longEdge - edge) < abs(rhs.longEdge - edge)
        } ?? .hd720
    }

    /// Whether a device offers any usable MultiCam format at all.
    static func hasAnyUsableFormat(_ formats: [FormatDescriptor]) -> Bool {
        formats.contains { $0.isMultiCamSupported && $0.isSupportedPixelFormat }
    }
}
