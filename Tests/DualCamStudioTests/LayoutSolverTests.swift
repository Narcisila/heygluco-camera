import CoreGraphics
import Testing

@testable import DualCamStudio

/// ``LayoutSolver`` is the single source of truth for where each camera goes, in
/// the preview *and* in the recorded file. A mistake here does not crash — it
/// silently records something different from what the user framed, which is the
/// hardest class of bug to notice. Hence the coverage.
@Suite("LayoutSolver")
struct LayoutSolverTests {

    private let portraitAspect: CGFloat = 9.0 / 16.0
    private let landscapeAspect: CGFloat = 16.0 / 9.0

    // MARK: - Fullscreen + picture in picture

    @Test("Fullscreen layouts put the right camera underneath, filling the frame")
    func fullscreenPlacement() {
        let frontFirst = LayoutSolver.solve(
            LayoutConfiguration(layout: .frontFullscreen),
            containerAspect: portraitAspect
        )
        #expect(frontFirst.base.source == .front)
        #expect(frontFirst.base.frame == CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(frontFirst.base.isPictureInPicture == false)

        #expect(frontFirst.overlay?.source == .rear)
        #expect(frontFirst.overlay?.isPictureInPicture == true)

        let rearFirst = LayoutSolver.solve(
            LayoutConfiguration(layout: .rearFullscreen),
            containerAspect: portraitAspect
        )
        #expect(rearFirst.base.source == .rear)
        #expect(rearFirst.overlay?.source == .front)
    }

    @Test("The picture-in-picture window is square in normalized space", arguments: [
        PiPSize.small, .medium, .large,
    ])
    func windowIsSquareInNormalizedSpace(size: PiPSize) {
        // The window keeps the container's aspect ratio, so normalizing a
        // container of any shape to the unit square makes it f × f. If this ever
        // stops holding, the clamping maths in `clampedCenter` is wrong too.
        let solution = LayoutSolver.solve(
            LayoutConfiguration(layout: .rearFullscreen, pip: PiPPlacement(size: size)),
            containerAspect: portraitAspect
        )
        let window = try! #require(solution.pictureInPicture)
        #expect(window.frame.width == size.fractionOfLongEdge)
        #expect(window.frame.height == size.fractionOfLongEdge)
    }

    @Test("Larger sizes really are larger")
    func sizesAreOrdered() {
        #expect(PiPSize.small.fractionOfLongEdge < PiPSize.medium.fractionOfLongEdge)
        #expect(PiPSize.medium.fractionOfLongEdge < PiPSize.large.fractionOfLongEdge)
        #expect(PiPSize.small.next == .medium)
        #expect(PiPSize.medium.next == .large)
        #expect(PiPSize.large.next == .small)
    }

    // MARK: - Clamping

    @Test("A window dragged far outside is pulled fully back inside", arguments: [
        CGPoint(x: -5, y: -5),
        CGPoint(x: 5, y: 5),
        CGPoint(x: -2, y: 3),
        CGPoint(x: 0.5, y: 99),
    ])
    func clampingKeepsWindowOnScreen(center: CGPoint) {
        for aspect in [portraitAspect, landscapeAspect, 1.0] {
            let solution = LayoutSolver.solve(
                LayoutConfiguration(
                    layout: .rearFullscreen,
                    pip: PiPPlacement(size: .large, normalizedCenter: center)
                ),
                containerAspect: aspect
            )
            let frame = try! #require(solution.pictureInPicture).frame

            #expect(frame.minX >= -0.0001, "left edge escaped at aspect \(aspect)")
            #expect(frame.minY >= -0.0001, "top edge escaped at aspect \(aspect)")
            #expect(frame.maxX <= 1.0001, "right edge escaped at aspect \(aspect)")
            #expect(frame.maxY <= 1.0001, "bottom edge escaped at aspect \(aspect)")
        }
    }

    @Test("A centre already inside the safe area is left alone")
    func clampingIsIdentityInsideBounds() {
        let center = CGPoint(x: 0.5, y: 0.5)
        let clamped = LayoutSolver.clampedCenter(
            center,
            windowSize: PiPSize.small.fractionOfLongEdge,
            containerAspect: portraitAspect
        )
        #expect(abs(clamped.x - center.x) < 0.0001)
        #expect(abs(clamped.y - center.y) < 0.0001)
    }

    @Test("A window too big for the container is centred rather than trapped")
    func oversizedWindowIsCentred() {
        let clamped = LayoutSolver.clampedCenter(
            CGPoint(x: 0.1, y: 0.1),
            windowSize: 1.5,
            containerAspect: portraitAspect
        )
        #expect(abs(clamped.x - 0.5) < 0.0001)
        #expect(abs(clamped.y - 0.5) < 0.0001)
    }

    @Test("Margins look equally thick on both axes")
    func marginsCompensateForAspect() {
        // In a 9:16 portrait container the width is the short edge, so the
        // vertical margin must be the *smaller* normalized number to end up the
        // same number of points as the horizontal one.
        let portrait = LayoutSolver.normalizedMargin(0.1, containerAspect: portraitAspect)
        #expect(portrait.width == 0.1)
        #expect(portrait.height < portrait.width)

        let landscape = LayoutSolver.normalizedMargin(0.1, containerAspect: landscapeAspect)
        #expect(landscape.height == 0.1)
        #expect(landscape.width < landscape.height)

        let square = LayoutSolver.normalizedMargin(0.1, containerAspect: 1)
        #expect(square.width == square.height)
    }

    // MARK: - Splits

    @Test("Vertical split stacks the halves, primary on top")
    func verticalSplit() {
        let solution = LayoutSolver.solve(
            LayoutConfiguration(layout: .verticalSplit, splitPrimary: .rear),
            containerAspect: portraitAspect
        )
        #expect(solution.placement(for: .rear)?.frame == CGRect(x: 0, y: 0, width: 1, height: 0.5))
        #expect(solution.placement(for: .front)?.frame == CGRect(x: 0, y: 0.5, width: 1, height: 0.5))
        #expect(solution.placements.allSatisfy { !$0.isPictureInPicture })
    }

    @Test("Horizontal split sits the halves side by side, primary leading")
    func horizontalSplit() {
        let solution = LayoutSolver.solve(
            LayoutConfiguration(layout: .horizontalSplit, splitPrimary: .front),
            containerAspect: landscapeAspect
        )
        #expect(solution.placement(for: .front)?.frame == CGRect(x: 0, y: 0, width: 0.5, height: 1))
        #expect(solution.placement(for: .rear)?.frame == CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
    }

    @Test("Split halves together cover the whole frame with no gap or overlap", arguments: [
        VideoLayout.verticalSplit, .horizontalSplit,
    ])
    func splitsTileExactly(layout: VideoLayout) {
        let solution = LayoutSolver.solve(
            LayoutConfiguration(layout: layout),
            containerAspect: portraitAspect
        )
        let area = solution.placements.reduce(0) { $0 + $1.frame.width * $1.frame.height }
        #expect(abs(area - 1) < 0.0001)
        #expect(!solution.placements[0].frame.intersects(solution.placements[1].frame))
    }

    @Test("Solo fills the output and follows repeated camera swaps")
    func soloCapture() {
        for aspect in [portraitAspect, landscapeAspect] {
            var configuration = AppSettings.default.initialLayoutConfiguration
            for source in [CameraSource.front, .rear, .front] {
                let output = LayoutSolver.solve(configuration, containerAspect: aspect)
                #expect(output.placements.count == 1)
                #expect(output.base.source == source)
                #expect(output.base.frame == CGRect(x: 0, y: 0, width: 1, height: 1))
                #expect(output.overlay == nil)
                #expect(output.placement(for: source.opposite) == nil)
                configuration.swapSources()
            }
        }
    }

    // MARK: - Swapping

    @Test("Swapping exchanges the two cameras in every layout", arguments: VideoLayout.allCases)
    func swappingExchangesSources(layout: VideoLayout) {
        var configuration = LayoutConfiguration(layout: layout, splitPrimary: .rear)
        let before = LayoutSolver.solve(configuration, containerAspect: portraitAspect)

        configuration.swapSources()
        let after = LayoutSolver.solve(configuration, containerAspect: portraitAspect)

        if layout == .solo {
            #expect(before.placements.count == 1)
            #expect(after.placements.count == 1)
            #expect(before.base.source == .rear)
            #expect(after.base.source == .front)
            return
        }
        #expect(before.base.source == after.overlay?.source)
        #expect(before.overlay?.source == after.base.source)
        // The arrangement itself is untouched — only who is where.
        #expect(before.base.frame == after.base.frame)
        #expect(before.overlay?.frame == after.overlay?.frame)
    }

    @Test("The dominant camera is the one shown largest")
    func dominantSource() {
        #expect(LayoutConfiguration(layout: .frontFullscreen).dominantSource == .front)
        #expect(LayoutConfiguration(layout: .rearFullscreen).dominantSource == .rear)
        #expect(
            LayoutConfiguration(layout: .verticalSplit, splitPrimary: .front).dominantSource == .front
        )
    }

    // MARK: - Degenerate input

    @Test("Nonsense container aspects fall back instead of producing NaN", arguments: [
        CGFloat(0), CGFloat(-1), CGFloat.nan, CGFloat.infinity,
    ])
    func degenerateAspectsAreSafe(aspect: CGFloat) {
        let solution = LayoutSolver.solve(
            LayoutConfiguration(layout: .rearFullscreen),
            containerAspect: aspect
        )
        for placement in solution.placements {
            #expect(placement.frame.origin.x.isFinite)
            #expect(placement.frame.origin.y.isFinite)
            #expect(placement.frame.width.isFinite)
            #expect(placement.frame.height.isFinite)
        }
    }

    // MARK: - Projection into a concrete size

    @Test("Normalized frames project into points correctly")
    func projection() {
        let solution = LayoutSolver.solve(
            LayoutConfiguration(layout: .verticalSplit, splitPrimary: .rear),
            containerAspect: portraitAspect
        )
        let size = CGSize(width: 1080, height: 1920)

        #expect(solution.placement(for: .rear)?.rect(in: size) == CGRect(x: 0, y: 0, width: 1080, height: 960))
        #expect(solution.placement(for: .front)?.rect(in: size) == CGRect(x: 0, y: 960, width: 1080, height: 960))
    }

    @Test("Corner radius scales with the window, not the container")
    func cornerRadiusScales() {
        let solution = LayoutSolver.solve(
            LayoutConfiguration(layout: .rearFullscreen, pip: PiPPlacement(size: .large)),
            containerAspect: portraitAspect
        )
        let window = try! #require(solution.pictureInPicture)
        let size = CGSize(width: 1080, height: 1920)
        let rect = window.rect(in: size)

        let expected = min(rect.width, rect.height) * LayoutMetrics.pipCornerRadiusFraction
        #expect(abs(window.cornerRadius(in: size) - expected) < 0.0001)
        #expect(window.cornerRadius(in: size) > 0)

        // Full-bleed placements are square-cornered.
        #expect(solution.base.cornerRadius(in: size) == 0)
    }
}
