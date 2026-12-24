import ImageIO
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import Foundation
import Metal

/// Draws the two camera streams into a single output frame.
///
/// Runs on the video data output queue, once per output frame, so everything
/// here is on the hot path. Three decisions follow from that:
///
/// - A **Metal-backed `CIContext`** created once and reused. Building one per
///   frame would recompile shaders continuously.
/// - **Colour management disabled** (`workingColorSpace: NSNull()`). Both inputs
///   and the output are the same 8-bit bi-planar YCbCr flavour, so there is
///   genuinely nothing to convert, and leaving it on costs a full-frame pass.
/// - The rounded-corner **mask is cached**. It only changes when the picture-in-
///   picture window is resized or moved, which is orders of magnitude rarer than
///   the frame rate.
///
/// Geometry comes from ``LayoutSolver`` — the same solution the preview lays
/// itself out with — so the recording frames exactly what the user saw.
final class FrameCompositor {

    /// Pixel dimensions of the composed output. Fixed for a whole recording.
    let outputSize: CGSize

    private let gluco: CIImage?
    private lazy var waveFrames: [CIImage] = {
        let edge = min(outputSize.width, outputSize.height)
        let width = edge * LayoutMetrics.glucoWidth
        let pad = edge * LayoutMetrics.glucoInset
        let transform = CGAffineTransform(translationX: outputSize.width - width - pad, y: pad)
        return GlucoWave.shared.frames.map { frame in
            let scale = width / CGFloat(frame.width)
            return CIImage(cgImage: frame).transformed(by: transform.scaledBy(x: scale, y: scale))
        }
    }()
    private let context: CIContext
    private let backgroundColor: CIImage

    /// Cache for the picture-in-picture corner mask, keyed by the rectangle and
    /// radius it was built for.
    private var cachedMask: (rect: CGRect, radius: CGFloat, image: CIImage)?

    init?(outputSize: CGSize) {
        guard outputSize.width >= 2, outputSize.height >= 2 else { return nil }
        guard let device = MTLCreateSystemDefaultDevice() else {
            Log.recording.error("No Metal device — cannot composite frames")
            return nil
        }

        self.outputSize = outputSize
        if let url = Bundle.main.url(forResource: "Gluco", withExtension: "png"),
           let original = CIImage(contentsOf: url), original.extent.width > 0 {
            let edge = min(outputSize.width, outputSize.height)
            let width = edge * LayoutMetrics.glucoWidth
            let scale = width / original.extent.width
            let pad = edge * LayoutMetrics.glucoInset
            self.gluco = original.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(by: CGAffineTransform(translationX: outputSize.width - width - pad, y: pad))
        } else {
            self.gluco = nil
        }
        self.context = CIContext(
            mtlDevice: device,
            options: [
                .workingColorSpace: NSNull(),
                .outputColorSpace: NSNull(),
                // Intermediates are never reused across frames here, so caching
                // them only grows memory.
                .cacheIntermediates: false,
                .name: "HeyGlucoCompositor",
            ]
        )
        self.backgroundColor = CIImage(color: .black).cropped(
            to: CGRect(origin: .zero, size: outputSize)
        )
    }

    /// Composes one output frame.
    ///
    /// - Parameters:
    ///   - buffers: the most recent pixel buffer for each camera. A camera may be
    ///     missing for the first frame or two after start-up, in which case its
    ///     region is left black rather than the frame being dropped.
    ///   - solution: geometry from ``LayoutSolver``, in normalized top-left-origin
    ///     coordinates.
    ///   - destination: a buffer from the writer's pool to render into.
    func compose(
        buffers: [CameraSource: CVPixelBuffer],
        solution: LayoutSolution,
        showsGluco: Bool = false,
        waveTime: TimeInterval? = nil,
        into destination: CVPixelBuffer
    ) {
        var image = backgroundColor

        // Back-to-front, so the picture-in-picture window lands on top.
        for placement in solution.placements.sorted(by: { $0.zIndex < $1.zIndex }) {
            guard let buffer = buffers[placement.source] else { continue }
            image = draw(buffer, placement: placement, over: image)
        }

        if showsGluco {
            if let waveTime, !waveFrames.isEmpty {
                image = waveFrames[GlucoWave.index(at: waveTime)].composited(over: image)
            } else if let gluco {
                image = gluco.composited(over: image)
            }
        }
        context.render(
            image,
            to: destination,
            bounds: CGRect(origin: .zero, size: outputSize),
            colorSpace: nil
        )
    }

    // MARK: - Drawing

    private func draw(
        _ buffer: CVPixelBuffer,
        placement: VideoPlacement,
        over background: CIImage
    ) -> CIImage {
        let source = CIImage(cvPixelBuffer: buffer)
        let sourceSize = source.extent.size
        guard sourceSize.width > 0, sourceSize.height > 0 else { return background }

        // `LayoutSolver` works top-left-origin like the UI; Core Image is
        // bottom-left-origin. Flip once, here, rather than teaching the solver
        // about two conventions.
        let destination = AspectFill.flippedVertically(
            placement.rect(in: outputSize),
            containerHeight: outputSize.height
        )

        // Scale to cover, centre, then crop — matching `.resizeAspectFill` on
        // the preview layer exactly. Scale and translate are concatenated into a
        // single transform so Core Image sees one node, not two.
        let fitted = AspectFill.fittedRect(sourceSize: sourceSize, in: destination)
        let scale = AspectFill.scale(sourceSize: sourceSize, destinationSize: destination.size)
        let transform = CGAffineTransform(translationX: fitted.origin.x, y: fitted.origin.y)
            .scaledBy(x: scale, y: scale)

        var placed = source
            .transformed(by: transform)
            .cropped(to: destination)

        let radius = placement.cornerRadius(in: outputSize)
        if radius > 0, let mask = mask(for: destination, radius: radius) {
            placed = placed.applyingFilter(
                "CIBlendWithMask",
                parameters: [
                    kCIInputBackgroundImageKey: background,
                    kCIInputMaskImageKey: mask,
                ]
            )
            return placed.cropped(to: background.extent)
        }

        return placed.composited(over: background)
    }

    /// A white rounded rectangle used as an alpha mask, cached between frames.
    private func mask(for rect: CGRect, radius: CGFloat) -> CIImage? {
        if let cached = cachedMask, cached.rect == rect, cached.radius == radius {
            return cached.image
        }

        let generator = CIFilter.roundedRectangleGenerator()
        generator.extent = rect
        generator.radius = Float(min(radius, min(rect.width, rect.height) / 2))
        generator.color = CIColor.white

        guard let image = generator.outputImage?.cropped(to: rect) else { return nil }
        cachedMask = (rect, radius, image)
        return image
    }
}

/// 10 columns, six rows, sampled every fourth source frame from
/// gluco-animation-wave-hand.json. The transparent canvas is fixed across poses.
/// Only immutable CGImages are shared between the UI, video queue and exporter.
final class GlucoWave: @unchecked Sendable {
    static let shared = GlucoWave()
    static let period: TimeInterval = 4
    let frames: [CGImage]

    private init() {
        frames = Self.loadFrames()
    }

    private static func loadFrames() -> [CGImage] {
        guard let url = Bundle.main.url(forResource: "GlucoWave", withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let sheet = CGImageSourceCreateImageAtIndex(source, 0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              sheet.width == 2400, sheet.height == 1608 else { return [] }
        var result: [CGImage] = []
        for i in 0..<60 {
            let rect = CGRect(x: (i % 10) * 240, y: (i / 10) * 268, width: 240, height: 268)
            guard let frame = sheet.cropping(to: rect) else { return [] }
            result.append(frame)
        }
        return result
    }

    static func index(at seconds: TimeInterval) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return min(59, Int(seconds.truncatingRemainder(dividingBy: period) * 15))
    }
}
