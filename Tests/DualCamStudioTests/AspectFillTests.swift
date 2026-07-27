import CoreGraphics
import Testing

@testable import DualCamStudio

/// The preview crops with `.resizeAspectFill`; the compositor has to reproduce
/// that crop exactly or the recording is framed differently from the preview.
/// These tests pin down the maths that keeps the two honest.
@Suite("AspectFill")
struct AspectFillTests {

    @Test("Scaling covers the destination on both axes")
    func scaleCovers() {
        // A 16:9 source into a 9:16 destination has to scale by width.
        let scale = AspectFill.scale(
            sourceSize: CGSize(width: 1920, height: 1080),
            destinationSize: CGSize(width: 1080, height: 1920)
        )
        #expect(abs(scale - 1920.0 / 1080.0) < 0.0001)

        let scaled = CGSize(width: 1920 * scale, height: 1080 * scale)
        #expect(scaled.width >= 1080 - 0.0001)
        #expect(scaled.height >= 1920 - 0.0001)
    }

    @Test("An exact aspect match scales without cropping anything")
    func exactMatchDoesNotCrop() {
        let source = CGSize(width: 1920, height: 1080)
        let crop = AspectFill.sourceCropRect(
            sourceSize: source,
            destinationSize: CGSize(width: 960, height: 540)
        )
        #expect(abs(crop.width - source.width) < 0.0001)
        #expect(abs(crop.height - source.height) < 0.0001)
        #expect(abs(crop.origin.x) < 0.0001)
        #expect(abs(crop.origin.y) < 0.0001)
    }

    @Test("The crop is centred and stays inside the source")
    func cropIsCentredAndInBounds() {
        let source = CGSize(width: 1920, height: 1080)
        let crop = AspectFill.sourceCropRect(
            sourceSize: source,
            destinationSize: CGSize(width: 1080, height: 1920)
        )
        // Portrait destination from a landscape source: the sides get trimmed,
        // the full height survives.
        #expect(crop.height == source.height)
        #expect(crop.width < source.width)
        #expect(abs(crop.midX - source.width / 2) < 0.0001)
        #expect(crop.minX >= 0)
        #expect(crop.maxX <= source.width + 0.0001)
    }

    @Test("The fitted rect covers the destination and is centred on it")
    func fittedRectCoversAndCentres() {
        let destination = CGRect(x: 100, y: 200, width: 300, height: 400)
        let fitted = AspectFill.fittedRect(
            sourceSize: CGSize(width: 1920, height: 1080),
            in: destination
        )
        #expect(fitted.width >= destination.width - 0.0001)
        #expect(fitted.height >= destination.height - 0.0001)
        #expect(abs(fitted.midX - destination.midX) < 0.0001)
        #expect(abs(fitted.midY - destination.midY) < 0.0001)
        #expect(fitted.contains(destination.insetBy(dx: 0.001, dy: 0.001)))
    }

    @Test("The fitted rect keeps the source's aspect ratio")
    func fittedRectPreservesAspect() {
        let source = CGSize(width: 4032, height: 3024)
        let fitted = AspectFill.fittedRect(
            sourceSize: source,
            in: CGRect(x: 0, y: 0, width: 390, height: 844)
        )
        let sourceAspect = source.width / source.height
        let fittedAspect = fitted.width / fitted.height
        #expect(abs(sourceAspect - fittedAspect) < 0.0001)
    }

    @Test("Degenerate sizes return 1 rather than NaN or infinity", arguments: [
        CGSize(width: 0, height: 100),
        CGSize(width: 100, height: 0),
        CGSize(width: -10, height: 10),
        CGSize(width: CGFloat.nan, height: 100),
        CGSize(width: CGFloat.infinity, height: 100),
    ])
    func degenerateSizesAreSafe(bad: CGSize) {
        let asSource = AspectFill.scale(sourceSize: bad, destinationSize: CGSize(width: 100, height: 100))
        #expect(asSource == 1)

        let asDestination = AspectFill.scale(sourceSize: CGSize(width: 100, height: 100), destinationSize: bad)
        #expect(asDestination == 1)
    }

    @Test("Vertical flip is its own inverse")
    func flipRoundTrips() {
        let rect = CGRect(x: 10, y: 20, width: 30, height: 40)
        let height: CGFloat = 100

        let flipped = AspectFill.flippedVertically(rect, containerHeight: height)
        #expect(flipped.origin.y == height - rect.origin.y - rect.height)
        #expect(flipped.origin.x == rect.origin.x)
        #expect(flipped.size == rect.size)

        #expect(AspectFill.flippedVertically(flipped, containerHeight: height) == rect)
    }

    @Test("A top-left rect maps to the bottom-left in Core Image space")
    func flipMovesTopToBottom() {
        // The top-left quarter in UIKit coordinates.
        let topLeft = CGRect(x: 0, y: 0, width: 50, height: 50)
        let flipped = AspectFill.flippedVertically(topLeft, containerHeight: 100)
        // ...becomes the upper half in Core Image's bottom-left space.
        #expect(flipped == CGRect(x: 0, y: 50, width: 50, height: 50))
    }
}
