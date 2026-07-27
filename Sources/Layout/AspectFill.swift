import CoreGraphics
import Foundation

/// Aspect-fill geometry, shared by the preview and the recorded composition.
///
/// `AVCaptureVideoPreviewLayer` crops with `.resizeAspectFill`, so the offscreen
/// compositor has to reproduce exactly the same crop or the recording would be
/// framed differently from what the user lined up on screen. Keeping that maths
/// in one pure, tested place is the whole point of this type.
enum AspectFill {

    /// The uniform scale that makes `sourceSize` cover `destinationSize` completely.
    ///
    /// Returns `1` for degenerate inputs rather than a NaN or infinity, so a
    /// transient zero-sized container can never poison a render.
    static func scale(sourceSize: CGSize, destinationSize: CGSize) -> CGFloat {
        guard sourceSize.width > 0, sourceSize.height > 0,
              destinationSize.width > 0, destinationSize.height > 0,
              sourceSize.width.isFinite, sourceSize.height.isFinite,
              destinationSize.width.isFinite, destinationSize.height.isFinite
        else { return 1 }

        return max(
            destinationSize.width / sourceSize.width,
            destinationSize.height / sourceSize.height
        )
    }

    /// Where to place the *scaled* source image so that it covers `destination`
    /// and is centred on it.
    ///
    /// The returned rectangle is at least as large as `destination` on both
    /// axes; the caller crops it back down to `destination`. Coordinates are in
    /// whatever space `destination` is in — this function is origin-agnostic
    /// because it only ever centres.
    static func fittedRect(sourceSize: CGSize, in destination: CGRect) -> CGRect {
        let factor = scale(sourceSize: sourceSize, destinationSize: destination.size)
        let scaled = CGSize(
            width: sourceSize.width * factor,
            height: sourceSize.height * factor
        )
        return CGRect(
            x: destination.midX - scaled.width / 2,
            y: destination.midY - scaled.height / 2,
            width: scaled.width,
            height: scaled.height
        )
    }

    /// The region of the *source* image that survives the crop, in source pixels
    /// with a top-left origin.
    ///
    /// Useful for reasoning about how much of each camera's field of view is
    /// actually being recorded, and it is the natural thing to assert on in tests.
    static func sourceCropRect(sourceSize: CGSize, destinationSize: CGSize) -> CGRect {
        let factor = scale(sourceSize: sourceSize, destinationSize: destinationSize)
        guard factor > 0, factor.isFinite else {
            return CGRect(origin: .zero, size: sourceSize)
        }

        let visible = CGSize(
            width: min(destinationSize.width / factor, sourceSize.width),
            height: min(destinationSize.height / factor, sourceSize.height)
        )
        return CGRect(
            x: (sourceSize.width - visible.width) / 2,
            y: (sourceSize.height - visible.height) / 2,
            width: visible.width,
            height: visible.height
        )
    }

    /// Converts a top-left-origin rectangle (UIKit, SwiftUI, ``LayoutSolver``)
    /// into the bottom-left-origin space Core Image renders in.
    ///
    /// - Parameter containerHeight: height of the space the rectangle lives in.
    static func flippedVertically(_ rect: CGRect, containerHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: containerHeight - rect.origin.y - rect.height,
            width: rect.width,
            height: rect.height
        )
    }
}
