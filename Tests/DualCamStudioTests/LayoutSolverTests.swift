import CoreImage
import Foundation
import AVFoundation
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
        var configuration = LayoutConfiguration(layout: layout, soloSource: .rear)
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
            LayoutConfiguration(layout: .solo, soloSource: .front).dominantSource == .front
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
            LayoutConfiguration(layout: .solo, soloSource: .rear),
            containerAspect: portraitAspect
        )
        let size = CGSize(width: 1080, height: 1920)

        #expect(solution.placement(for: .rear)?.rect(in: size) == CGRect(x: 0, y: 0, width: 1080, height: 1920))
        #expect(solution.placement(for: .front) == nil)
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

@Suite("Screen recording")
struct ScreenGeometryTests {
    @Test("Reject picker frames, queued frames and frames after return")
    func screenGate() {
        var gate = ScreenGate()
        let cut = CMTime(value: 100, timescale: 30)
        #expect(!gate.accepts(cut))
        gate.start(at: cut)
        #expect(!gate.accepts(.invalid))
        #expect(!gate.accepts(CMTime(value: 99, timescale: 30)))
        #expect(gate.accepts(cut))
        #expect(gate.accepts(CMTime(value: 101, timescale: 30)))
        gate.stop()
        #expect(!gate.accepts(CMTime(value: 102, timescale: 30)))
    }

    @Test("The screen fits inside the camera frame without cropping")
    func fitScreen() {
        for size in [CGSize(width: 1179, height: 2556), CGSize(width: 2556, height: 1179)] {
            for canvas in [CGSize(width: 1080, height: 1920), CGSize(width: 1920, height: 1080)] {
                for rotation in [CGAffineTransform.identity, CGAffineTransform(rotationAngle: .pi / 2)] {
                    let transform = TakeGeometry.fit(size, transform: rotation, into: canvas)
                    let box = CGRect(origin: .zero, size: size).applying(transform)
                    #expect(abs(box.midX - canvas.width / 2) < 0.001)
                    #expect(abs(box.midY - canvas.height / 2) < 0.001)
                    #expect(box.width <= canvas.width + 0.001)
                    #expect(box.height <= canvas.height + 0.001)
                    #expect(abs(box.width - canvas.width) < 0.001 || abs(box.height - canvas.height) < 0.001)
                }
            }
        }
    }
}

@Suite("Gluco overlay")
struct GlucoOverlayTests {
    @Test func waveTiming() {
        #expect(GlucoWave.index(at: 0) == 0)
        #expect(GlucoWave.index(at: 2) == 30)
        #expect(GlucoWave.index(at: 3.999) == 59)
        #expect(GlucoWave.index(at: 4) == 0)
        #expect(GlucoWave.index(at: 8.1) == 1)
        #expect(GlucoWave.index(at: .nan) == 0)
    }

    @Test func previousSettingsAndWaveChoice() throws {
        let old = Data(#"{"showsGluco":true}"#.utf8)
        var settings = try JSONDecoder().decode(AppSettings.self, from: old)
        #expect(settings.showsGluco)
        #expect(!settings.animatesGluco)
        settings.animatesGluco = true
        let saved = try JSONEncoder().encode(settings)
        let loaded = try JSONDecoder().decode(AppSettings.self, from: saved)
        #expect(loaded.initialLayoutConfiguration.animatesGluco)
        #expect(loaded.initialLayoutConfiguration.showsGluco)
    }
}

@Suite("Gluco placement")
struct GlucoPlacementTests {
    @Test func boundsAndOrigin() {
        for size in [CGSize(width: 1080, height: 1920), CGSize(width: 1920, height: 1080)] {
            for animated in [false, true] {
                for width: CGFloat in [0.08, 0.15, 0.30] {
                    let p = GlucoPlacement(width: width)
                    let r = p.rect(in: size, animated: animated)
                    #expect(abs(size.width - r.maxX - 48.6) < 0.001)
                    #expect(abs(size.height - r.maxY - 48.6) < 0.001)
                    let corner = p.moved(by: CGSize(width: -5000, height: -5000), in: size, animated: animated)
                    #expect(corner.x == 0 && corner.y == 0)
                    let t = corner.rect(in: size, animated: animated)
                    let b = corner.rect(in: size, animated: animated, bottomOrigin: true)
                    #expect(abs(t.minY + b.maxY - size.height) < 0.001)
                    #expect(t.minX == b.minX)
                }
            }
        }
    }

    @Test func settingsMigration() throws {
        let old = Data(#"{"showsGluco":true,"animatesGluco":true}"#.utf8)
        var s = try JSONDecoder().decode(AppSettings.self, from: old)
        #expect(s.glucoPlacement == GlucoPlacement())
        #expect(s.animatesGluco && s.showsGluco)
        s.glucoPlacement = GlucoPlacement(x: 0.25, y: 0.5, width: 0.2, opacity: 0.6)
        let bytes = try JSONEncoder().encode(s)
        let saved = try JSONDecoder().decode(AppSettings.self, from: bytes)
        #expect(saved.initialLayoutConfiguration.glucoPlacement == s.glucoPlacement)
    }
}

@Suite("Screen return")
struct ScreenReturnTests {
    @Test func normalReturn() throws {
        let t = try #require(ReturnCover(screenStart: 3, screenLength: 10, cameraLength: 5, seconds: 1.8))
        #expect(abs(t.begin + t.enter - 11.2) < 0.0001)
        #expect(abs(t.begin + t.duration - 13.32) < 0.0001)
    }
    @Test func shortAndDisabled() throws {
        #expect(ReturnCover(screenStart: 1, screenLength: 10, cameraLength: 2, seconds: 0) == nil)
        #expect(ReturnCover(screenStart: 1, screenLength: 3, cameraLength: 0, seconds: 2) == nil)
        let t = try #require(ReturnCover(screenStart: 1, screenLength: 1, cameraLength: 0.3, seconds: 4))
        #expect(t.begin >= 1.29)
        #expect(t.begin + t.duration < 2.3)
    }
}

@Suite("Romanian captions")
struct CaptionTests {
    @Test func respectsPausesAndClipEnd() {
        let input = [
            CaptionWord(text: "Bună", time: 0, end: 0.33),
            CaptionWord(text: "ziua", time: 0.35, end: 0.6),
            CaptionWord(text: "HeyGluco", time: 1.4, end: 2.5)
        ]
        let cues = CaptionCue.group(input, duration: 2)
        #expect(cues.map(\.text) == ["Bună ziua", "HeyGluco"])
        #expect(cues.last?.end == 2)
        #expect(CaptionCue.valid(cues, duration: 2))
    }

    @Test func retimesEditedText() {
        var c = CaptionCue(start: 2, end: 4, text: "Dex Com", anchors: [0, 0.2])
        #expect(c.activeWord(at: 2.6) == 1)
        c.text = "Dexcom ONE+ și G7"
        #expect(c.activeWord(at: 2.6) == 1)
        #expect(c.activeWord(at: 3.9) == 3)
        #expect(c.start == 2 && c.end == 4)
    }

    @Test func rejectsInvalidCaptions() {
        let c = CaptionCue(start: 1, end: 2, text: "Șase ore")
        #expect(!CaptionCue.valid([c, c], duration: 3))
        #expect(!CaptionCue.valid([c], duration: 1.5))
        #expect(!CaptionCue.valid([CaptionCue(start: 0, end: 1, text: " ")], duration: 1))
    }

    @Test func upgradePreservesSettings() throws {
        let old = Data(#"{"showsGluco":true,"returnCoverSeconds":2.4}"#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: old)
        #expect(!settings.autoCaptions)
        #expect(settings.showsGluco)
        #expect(settings.returnCoverSeconds == 2.4)
    }
}

@Suite("Mirrored screen transitions")
struct PairedTransitionTests {
    @Test func reverseAndPreserveMiddle() throws {
        for length in [0.6, 1, 2, 4, 6, 20] {
            let pair = ReturnCover.pair(start: 3, length: length, before: 3, after: 3, first: 1.8, last: 1.8)
            let a = try #require(pair.first)
            let b = try #require(pair.last)
            #expect(a.reversed && !b.reversed)
            #expect(a.enter == b.exit && a.exit == b.enter && a.hold == b.hold)
            #expect(abs(a.begin + a.enter - 3) < 0.0001)
            #expect(b.begin - (a.begin + a.duration) >= length * 0.25 - 0.0001)
        }
    }

    @Test func independentControls() {
        let startOnly = ReturnCover.pair(start: 3, length: 10, before: 3, after: 0, first: 2, last: 2)
        #expect(startOnly.count == 1 && startOnly.first?.reversed == true)
        let endOnly = ReturnCover.pair(start: 3, length: 10, before: 3, after: 3, first: 0, last: 2)
        #expect(endOnly.count == 1 && endOnly.first?.reversed == false)
        #expect(ReturnCover.pair(start: 3, length: 10, before: 3, after: 3, first: 0, last: 0).isEmpty)
    }
}

@Suite("Caption continuity")
struct CaptionContinuityTests {
    @Test func threeClips() {
        let windows = CaptionWindow.plan(duration: 24, cuts: [7, 17])
        #expect(windows.map(\.start) == [0, 7, 17])
        let cues = windows.flatMap { window in
            CaptionCue.group(window.positioned([CaptionWord(text: "Salut", time: 0.5, end: 1)]),
                             duration: window.stop)
        }
        #expect(cues.map(\.start) == [0.5, 7.5, 17.5])
        #expect(CaptionCue.valid(cues, duration: 24))
    }

    @Test func revisionsAndPause() {
        var history = CaptionHistory()
        history.accept([CaptionWord(text: "Bun", time: 0.2, end: 0.5)])
        history.accept([CaptionWord(text: "Bună", time: 0.21, end: 0.6)])
        history.accept([])
        history.accept([CaptionWord(text: "Final", time: 5, end: 6)])
        #expect(history.words.map(\.text) == ["Bună", "Final"])
    }

    @Test func overlappingContext() {
        let windows = CaptionWindow.plan(duration: 33, cuts: [30, 30, -1, 45])
        #expect(windows.map(\.stop) == [15, 30, 33])
        #expect(windows.map(\.right) == [15.6, 30, 33])
        let words = windows.flatMap { window in
            window.positioned([CaptionWord(text: "test", time: 15.1 - window.left, end: 15.3 - window.left)])
        }
        #expect(words.count == 1)
    }
}

@Suite("Product carousel")
struct ProductCarouselTests {
    private func product(_ title: String, _ start: Double, _ end: Double) -> ShopCard {
        var item = ShopCard()
        item.name = title
        item.start = start
        item.end = end
        return item
    }

    @Test func automaticTiming() {
        var deck = ProductDeck()
        deck.items = (1...5).map { product("Product \($0)", 0, 1) }
        deck.mode = .auto
        deck.offset = 2
        deck.seconds = 3
        #expect(deck.scheduled.map(\.start) == [2, 5, 8, 11, 14])
        #expect(deck.valid(17))
        #expect(!deck.valid(16.99))
        deck.items.append(product("Extra", 1, 2))
        #expect(!deck.valid(60))
    }

    @Test func manualOrderAndGaps() {
        var deck = ProductDeck()
        deck.mode = .manual
        deck.items = [product("Last", 6, 9), product("First", 1, 4)]
        #expect(deck.scheduled.map(\.name) == ["First", "Last"])
        #expect(deck.valid(10))
        deck.items[1].end = 6
        #expect(deck.valid(10))
        deck.items[1].end = 6.1
        #expect(!deck.valid(10))
    }

    @Test func singleProductAndQR() {
        var deck = ProductDeck()
        deck.items = [product("One", 0, 3), ShopCard()]
        #expect(deck.scheduled.count == 1)
        #expect(deck.valid(3))
        deck.items[0].qr = true
        deck.items[0].link = "https://example.org"
        #expect(!deck.valid(3))
        deck.items[0].link = "https://heygluco.ro/"
        #expect(deck.valid(3))
    }
}

@Suite("Social Media Studio")
struct SocialStudioTests {
    @Test func subtitleTiming() {
        let cue = CaptionCue(start: 59.9998, end: 62.055, text: "Bună\nși bine ai venit!")
        let text = StudioSRT.encode([cue])
        #expect(text == "1\r\n00:01:00,000 --> 00:01:02,055\r\nBună și bine ai venit!\r\n\r\n")
        #expect(StudioSRT.stamp(3600005) == "01:00:00,005")
    }

    @Test func renderedFrames() {
        let input = CIImage(color: CIColor(red: 1, green: 0, blue: 0))
            .cropped(to: CGRect(x: 0, y: 0, width: 720, height: 1280))
        for format in StudioFormat.allCases {
            for fill in [true, false] {
                let frame = format.frame(input, fill: fill)
                #expect(frame.extent.size == (format.size ?? input.extent.size))
            }
        }
    }

    @Test func socialFormats() {
        #expect(StudioFormat.original.size == nil)
        #expect(StudioFormat.portrait.size == CGSize(width: 1080, height: 1920))
        #expect(StudioFormat.landscape.size == CGSize(width: 1920, height: 1080))
        #expect(StudioFormat.square.size == CGSize(width: 1080, height: 1080))
        #expect(StudioFormat.feed.size == CGSize(width: 1080, height: 1350))
    }
}

@Suite("Smart Silence Removal")
struct PauseEditingTests {
    @Test func protectScreenAndTransitions() {
        let spans = SilenceEdit.proposals([QuietSpan(start: 0, end: 15)], minimum: 1, padding: 0.25,
            protected: [QuietSpan(start: 4, end: 10), QuietSpan(start: 3, end: 5), QuietSpan(start: 9, end: 11)])
        #expect(spans == [QuietSpan(start: 0.25, end: 2.75), QuietSpan(start: 11.25, end: 14.75)])
    }

    @Test func sourceAndExportTiming() {
        let edit = SilenceEdit(cuts: [QuietSpan(start: 2, end: 4), QuietSpan(start: 6, end: 7)])
        #expect(edit.removed == 3)
        #expect(edit.output(1) == 1)
        #expect(edit.output(3) == 2)
        #expect(edit.source(2) == 4)
        #expect(edit.source(4) == 7)
        #expect(edit.source(edit.output(9)) == 9)
        let cues = edit.captions([CaptionCue(start: 8, end: 10, text: "Bună ziua")])
        #expect(cues.first?.start == 5)
        #expect(cues.first?.end == 7)
        #expect(StudioSRT.encode(cues).contains("00:00:05,000 --> 00:00:07,000"))
    }

    @Test func thresholdAndExclusions() {
        let spans = [QuietSpan(start: 0, end: 0.8), QuietSpan(start: 2, end: 3.5)]
        let cuts = SilenceEdit.proposals(spans, minimum: 1, padding: 0.25, protected: [])
        #expect(cuts == [QuietSpan(start: 2.25, end: 3.25)])
        #expect(SilenceEdit.proposals(spans, minimum: 2, padding: 0.3, protected: []).isEmpty)
        #expect(SilenceEdit.proposals(spans, minimum: 0.6, padding: 0.12, protected: []).count == 2)
        #expect(SilenceEdit().output(12) == 12)
    }
}
