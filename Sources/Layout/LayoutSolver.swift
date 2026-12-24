import CoreGraphics
import Foundation

/// Shared visual constants for the two-stream composition.
///
/// These are consumed by both the SwiftUI preview and the offscreen video
/// compositor so that the recorded file matches what the user saw.
enum LayoutMetrics {
    static let glucoWidth: CGFloat = 0.15
    static let glucoInset: CGFloat = 0.045
    /// Inset of the picture-in-picture window from the container edge, as a
    /// fraction of the container's **short** edge (so the gap looks equal on
    /// every side regardless of orientation).
    static let pipMarginFraction: CGFloat = 0.035

    /// Corner radius of the picture-in-picture window, as a fraction of the
    /// window's own short edge.
    static let pipCornerRadiusFraction: CGFloat = 0.11

    /// Corner radius of the halves in split layouts, as a fraction of the
    /// half's short edge. Zero — split halves meet flush, like a video wall.
    static let splitCornerRadiusFraction: CGFloat = 0
}

/// One camera stream's position within the unit container.
struct VideoPlacement: Equatable, Sendable {
    /// Which camera this rectangle shows.
    var source: CameraSource

    /// Destination rectangle in normalized container coordinates
    /// (`0...1` on both axes, **top-left origin**).
    var frame: CGRect

    /// `true` for the floating window in picture-in-picture layouts.
    var isPictureInPicture: Bool

    /// Corner radius as a fraction of this placement's own short edge.
    var cornerRadiusFraction: CGFloat

    /// Draw order — higher sits on top.
    var zIndex: Int

    /// The destination rectangle in a concrete coordinate space (points or pixels).
    func rect(in size: CGSize) -> CGRect {
        CGRect(
            x: frame.origin.x * size.width,
            y: frame.origin.y * size.height,
            width: frame.size.width * size.width,
            height: frame.size.height * size.height
        )
    }

    /// The corner radius in the same units as `size`.
    func cornerRadius(in size: CGSize) -> CGFloat {
        let rect = rect(in: size)
        return min(rect.width, rect.height) * cornerRadiusFraction
    }
}

/// The full arrangement of both streams for one frame.
struct LayoutSolution: Equatable, Sendable {
    /// One layer in Solo, two in PiP and split modes.
    var placements: [VideoPlacement]

    /// The stream drawn first, underneath everything else.
    var base: VideoPlacement { placements[0] }

    /// The stream drawn on top.
    var overlay: VideoPlacement? { placements.dropFirst().first }

    /// The floating window, if this layout has one.
    var pictureInPicture: VideoPlacement? {
        placements.first { $0.isPictureInPicture }
    }

    /// Looks up the placement for a given camera.
    func placement(for source: CameraSource) -> VideoPlacement? {
        placements.first { $0.source == source }
    }
}

/// Everything needed to describe an arrangement, as one value.
struct LayoutConfiguration: Equatable, Codable, Sendable {
    var layout: VideoLayout
    /// Which camera takes the first half in split layouts. Ignored by
    /// picture-in-picture layouts, which encode this in the layout case itself.
    var splitPrimary: CameraSource
    var showsGluco = false
    var pip: PiPPlacement

    init(
        layout: VideoLayout = .solo,
        splitPrimary: CameraSource = .front,
        pip: PiPPlacement = .default
    ) {
        self.layout = layout
        self.splitPrimary = splitPrimary
        self.pip = pip
    }

    /// Exchanges which camera is dominant, whichever layout is active.
    mutating func swapSources() {
        if layout.usesPictureInPicture {
            layout = layout.swappingSources
        } else {
            splitPrimary = splitPrimary.opposite
        }
    }

    /// The camera currently shown largest — used for the "primary" camera
    /// controls (focus, exposure, torch) and to drive frame pacing.
    var dominantSource: CameraSource {
        layout.fullscreenSource ?? splitPrimary
    }
}

/// Turns a ``LayoutConfiguration`` into concrete normalized rectangles.
///
/// This type is the **single source of truth** for composition geometry. The
/// SwiftUI preview lays its camera views out from this, and `FrameCompositor`
/// draws the recorded frame from the very same solution — which is what makes
/// the recording match the preview rather than merely resemble it.
///
/// Everything here is pure, synchronous and side-effect free, so it is fully
/// unit tested without a camera.
enum LayoutSolver {

    /// Solves the arrangement for a container of the given aspect ratio.
    ///
    /// - Parameters:
    ///   - configuration: layout, split ordering and picture-in-picture state.
    ///   - containerAspect: container `width / height`. Must be finite and
    ///     positive; non-conforming values fall back to `1`.
    /// - Returns: visible placements ordered back-to-front.
    static func solve(
        _ configuration: LayoutConfiguration,
        containerAspect: CGFloat
    ) -> LayoutSolution {
        let aspect = normalizedAspect(containerAspect)

        switch configuration.layout {
        case .solo:
            return LayoutSolution(placements: [
                VideoPlacement(source: configuration.dominantSource,
                               frame: CGRect(x: 0, y: 0, width: 1, height: 1),
                               isPictureInPicture: false, cornerRadiusFraction: 0, zIndex: 0)
            ])

        case .frontFullscreen, .rearFullscreen:
            // `fullscreenSource` is non-nil for both of these cases.
            let fullscreen = configuration.layout.fullscreenSource ?? .rear
            return pictureInPictureSolution(
                fullscreen: fullscreen,
                pip: configuration.pip,
                containerAspect: aspect
            )

        case .verticalSplit:
            return splitSolution(
                primary: configuration.splitPrimary,
                primaryFrame: CGRect(x: 0, y: 0, width: 1, height: 0.5),
                secondaryFrame: CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
            )

        case .horizontalSplit:
            return splitSolution(
                primary: configuration.splitPrimary,
                primaryFrame: CGRect(x: 0, y: 0, width: 0.5, height: 1),
                secondaryFrame: CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
            )
        }
    }

    // MARK: - Picture in picture

    private static func pictureInPictureSolution(
        fullscreen: CameraSource,
        pip: PiPPlacement,
        containerAspect: CGFloat
    ) -> LayoutSolution {
        let side = pip.size.fractionOfLongEdge
        let center = clampedCenter(
            pip.normalizedCenter,
            windowSize: side,
            containerAspect: containerAspect
        )

        let base = VideoPlacement(
            source: fullscreen,
            frame: CGRect(x: 0, y: 0, width: 1, height: 1),
            isPictureInPicture: false,
            cornerRadiusFraction: 0,
            zIndex: 0
        )
        let window = VideoPlacement(
            source: fullscreen.opposite,
            frame: CGRect(
                x: center.x - side / 2,
                y: center.y - side / 2,
                width: side,
                height: side
            ),
            isPictureInPicture: true,
            cornerRadiusFraction: LayoutMetrics.pipCornerRadiusFraction,
            zIndex: 1
        )
        return LayoutSolution(placements: [base, window])
    }

    /// Clamps a picture-in-picture centre so the whole window stays inside the
    /// container, honouring an equal-looking margin on all four sides.
    ///
    /// - Parameter windowSize: the window's normalized size. It is equal on both
    ///   axes because the window keeps the container's aspect ratio: normalizing
    ///   a container of any shape to the unit square scales a same-aspect
    ///   rectangle to `f × f`.
    static func clampedCenter(
        _ center: CGPoint,
        windowSize: CGFloat,
        containerAspect: CGFloat
    ) -> CGPoint {
        let aspect = normalizedAspect(containerAspect)
        let margin = normalizedMargin(
            LayoutMetrics.pipMarginFraction,
            containerAspect: aspect
        )
        let half = windowSize / 2

        return CGPoint(
            x: clamp(center.x, lower: margin.width + half, upper: 1 - margin.width - half),
            y: clamp(center.y, lower: margin.height + half, upper: 1 - margin.height - half)
        )
    }

    /// Converts a fraction of the container's short edge into per-axis
    /// normalized insets, so a margin that is 3.5% of the short edge looks the
    /// same thickness horizontally and vertically.
    static func normalizedMargin(
        _ fractionOfShortEdge: CGFloat,
        containerAspect: CGFloat
    ) -> CGSize {
        let aspect = normalizedAspect(containerAspect)
        if aspect <= 1 {
            // Portrait or square: the width is the short edge.
            return CGSize(width: fractionOfShortEdge, height: fractionOfShortEdge * aspect)
        } else {
            // Landscape: the height is the short edge.
            return CGSize(width: fractionOfShortEdge / aspect, height: fractionOfShortEdge)
        }
    }

    // MARK: - Splits

    private static func splitSolution(
        primary: CameraSource,
        primaryFrame: CGRect,
        secondaryFrame: CGRect
    ) -> LayoutSolution {
        LayoutSolution(placements: [
            VideoPlacement(
                source: primary,
                frame: primaryFrame,
                isPictureInPicture: false,
                cornerRadiusFraction: LayoutMetrics.splitCornerRadiusFraction,
                zIndex: 0
            ),
            VideoPlacement(
                source: primary.opposite,
                frame: secondaryFrame,
                isPictureInPicture: false,
                cornerRadiusFraction: LayoutMetrics.splitCornerRadiusFraction,
                zIndex: 1
            ),
        ])
    }

    // MARK: - Helpers

    /// Guards against zero, negative, NaN and infinite aspect ratios, which can
    /// briefly occur while SwiftUI is measuring a container.
    private static func normalizedAspect(_ aspect: CGFloat) -> CGFloat {
        guard aspect.isFinite, aspect > 0 else { return 1 }
        return aspect
    }

    private static func clamp(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        guard lower <= upper else {
            // The window is wider than the space available: centre it.
            return (lower + upper) / 2
        }
        return min(max(value, lower), upper)
    }
}
