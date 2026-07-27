import Foundation

/// One rung of the downgrade ladder: what to ask each camera for.
struct CapturePlanCandidate: Equatable, Sendable {
    /// Quality for the camera shown largest — the one the user is actually looking at.
    var primaryQuality: VideoQuality
    /// Quality for the other camera, which is often a small window.
    var secondaryQuality: VideoQuality
    var frameRate: CaptureFrameRate

    /// `true` when this rung asks for exactly what the user requested.
    func matchesRequest(quality: VideoQuality, frameRate: CaptureFrameRate) -> Bool {
        primaryQuality == quality && secondaryQuality == quality && self.frameRate == frameRate
    }
}

/// Generates the ordered list of configurations to try when the requested one
/// exceeds the device's MultiCam hardware budget.
///
/// `AVCaptureMultiCamSession.hardwareCost` is only knowable *after* formats are
/// applied inside a configuration block, so negotiation is necessarily a search.
/// Making the search order an explicit, pure, tested function keeps the policy
/// visible instead of buried in a loop inside the session setup.
///
/// ### Order of sacrifice
///
/// 1. **The secondary camera's resolution.** In every layout it is either a small
///    picture-in-picture window or one half of a split, so detail there is worth
///    the least.
/// 2. **Frame rate.** Noticeable, but a sharp 30 fps beats a soft 60.
/// 3. **The primary camera's resolution.** The last thing to go, because it is
///    the image the recording is really about.
enum CapturePlanLadder {

    /// Every configuration worth trying, best first.
    ///
    /// The first entry always matches the request exactly, so a device that can
    /// honour it pays nothing for this machinery.
    static func candidates(
        quality: VideoQuality,
        frameRate: CaptureFrameRate
    ) -> [CapturePlanCandidate] {
        var result: [CapturePlanCandidate] = []

        for primary in quality.descendingLadder {
            for rate in descendingRates(from: frameRate) {
                // The secondary camera is never asked for more than the primary:
                // spending hardware budget on the smaller window before the
                // larger one is never the right trade.
                for secondary in primary.descendingLadder {
                    result.append(
                        CapturePlanCandidate(
                            primaryQuality: primary,
                            secondaryQuality: secondary,
                            frameRate: rate
                        )
                    )
                }
            }
        }
        return result
    }

    /// The requested rate followed by every lower one.
    static func descendingRates(from frameRate: CaptureFrameRate) -> [CaptureFrameRate] {
        var rates: [CaptureFrameRate] = [frameRate]
        var current = frameRate
        while let lower = current.lowerRate {
            rates.append(lower)
            current = lower
        }
        return rates
    }
}
