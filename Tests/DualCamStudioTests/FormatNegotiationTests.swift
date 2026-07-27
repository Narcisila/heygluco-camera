import AVFoundation
import CoreMedia
import Testing

@testable import DualCamStudio

/// Format negotiation is the part of the app that can only be exercised against
/// real hardware — unless the logic is written against plain values, which is
/// exactly why ``FormatDescriptor`` exists. These tests are the payoff.
@Suite("Format negotiation")
struct FormatNegotiationTests {

    // MARK: - Helpers

    private func format(
        index: Int = 0,
        width: Int,
        height: Int,
        maxFrameRate: Double = 60,
        minFrameRate: Double = 1,
        multiCam: Bool = true,
        binned: Bool = false,
        subType: FourCharCode = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    ) -> FormatDescriptor {
        FormatDescriptor(
            index: index,
            width: width,
            height: height,
            minFrameRate: minFrameRate,
            maxFrameRate: maxFrameRate,
            isMultiCamSupported: multiCam,
            isBinned: binned,
            mediaSubType: subType
        )
    }

    /// Roughly what a modern iPhone's rear camera offers.
    private var typicalFormats: [FormatDescriptor] {
        [
            format(index: 0, width: 1280, height: 720),
            format(index: 1, width: 1920, height: 1080),
            format(index: 2, width: 1920, height: 1080, maxFrameRate: 120, binned: true),
            format(index: 3, width: 3840, height: 2160, maxFrameRate: 30),
            format(index: 4, width: 4032, height: 3024, multiCam: false),
        ]
    }

    // MARK: - Selection

    @Test("Picks the exact match when the device has one")
    func picksExactMatch() {
        let chosen = MultiCamFormatSelector.selectFormat(
            from: typicalFormats,
            quality: .hd1080,
            frameRate: .fps30
        )
        #expect(chosen?.longEdge == 1920)
    }

    @Test("Never picks a format the MultiCam session cannot use")
    func rejectsNonMultiCamFormats() {
        let onlyNonMultiCam = [format(width: 3840, height: 2160, multiCam: false)]
        #expect(
            MultiCamFormatSelector.selectFormat(
                from: onlyNonMultiCam,
                quality: .uhd4K,
                frameRate: .fps30
            ) == nil
        )
    }

    @Test("Rejects 10-bit HDR formats the compositor cannot handle")
    func rejectsUnsupportedPixelFormats() {
        let hdrOnly = [
            format(width: 1920, height: 1080, subType: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        ]
        #expect(
            MultiCamFormatSelector.selectFormat(from: hdrOnly, quality: .hd1080, frameRate: .fps30) == nil
        )
        #expect(MultiCamFormatSelector.hasAnyUsableFormat(hdrOnly) == false)
    }

    @Test("Rejects formats that cannot reach the requested frame rate")
    func respectsFrameRate() {
        let thirtyOnly = [format(width: 3840, height: 2160, maxFrameRate: 30)]
        #expect(
            MultiCamFormatSelector.selectFormat(from: thirtyOnly, quality: .uhd4K, frameRate: .fps60) == nil
        )
        #expect(
            MultiCamFormatSelector.selectFormat(from: thirtyOnly, quality: .uhd4K, frameRate: .fps30) != nil
        )
    }

    @Test("Prefers the largest format that does not exceed the target")
    func prefersAtOrBelowTarget() {
        let chosen = MultiCamFormatSelector.selectFormat(
            from: typicalFormats,
            quality: .uhd4K,
            frameRate: .fps30
        )
        // 4032×3024 is bigger but not MultiCam-capable, so 4K wins.
        #expect(chosen?.longEdge == 3840)

        let downscaled = MultiCamFormatSelector.selectFormat(
            from: typicalFormats,
            quality: .hd720,
            frameRate: .fps30
        )
        #expect(downscaled?.longEdge == 1280)
    }

    @Test("Falls back upwards rather than failing when nothing is small enough")
    func fallsBackAboveTarget() {
        let bigOnly = [
            format(index: 0, width: 3840, height: 2160),
            format(index: 1, width: 1920, height: 1080),
        ]
        let chosen = MultiCamFormatSelector.selectFormat(
            from: bigOnly.filter { $0.longEdge >= 1920 },
            quality: .hd720,
            frameRate: .fps30
        )
        // Nothing at or below 720p exists, so it takes the *smallest* thing above.
        #expect(chosen?.longEdge == 1920)
    }

    @Test("Prefers the unbinned format when two are the same size")
    func prefersUnbinned() {
        let candidates = [
            format(index: 0, width: 1920, height: 1080, binned: true),
            format(index: 1, width: 1920, height: 1080, binned: false),
        ]
        let chosen = MultiCamFormatSelector.selectFormat(
            from: candidates,
            quality: .hd1080,
            frameRate: .fps30
        )
        #expect(chosen?.isBinned == false)
        #expect(chosen?.index == 1)
    }

    @Test("Reports the quality band a format really lands in")
    func effectiveQuality() {
        #expect(MultiCamFormatSelector.effectiveQuality(for: format(width: 1920, height: 1080)) == .hd1080)
        #expect(MultiCamFormatSelector.effectiveQuality(for: format(width: 3840, height: 2160)) == .uhd4K)
        #expect(MultiCamFormatSelector.effectiveQuality(for: format(width: 1280, height: 720)) == .hd720)
        // An in-between format is described by whichever rung it is nearest.
        #expect(MultiCamFormatSelector.effectiveQuality(for: format(width: 2560, height: 1440)) == .hd1080)
    }

    @Test("Frame rate matching tolerates 29.97-style rates")
    func frameRateTolerance() {
        let ntsc = format(width: 1920, height: 1080, maxFrameRate: 29.97)
        #expect(ntsc.supports(frameRate: 30))
        #expect(ntsc.supports(frameRate: 24))
        #expect(!ntsc.supports(frameRate: 60))
    }

    // MARK: - The downgrade ladder

    @Test("The first rung is always exactly what was asked for")
    func ladderStartsWithTheRequest() {
        for quality in VideoQuality.allCases {
            for rate in CaptureFrameRate.allCases {
                let candidates = CapturePlanLadder.candidates(quality: quality, frameRate: rate)
                let first = try! #require(candidates.first)
                #expect(first.matchesRequest(quality: quality, frameRate: rate))
            }
        }
    }

    @Test("The secondary camera is never asked for more than the primary")
    func secondaryNeverExceedsPrimary() {
        let candidates = CapturePlanLadder.candidates(quality: .uhd4K, frameRate: .fps60)
        #expect(!candidates.isEmpty)
        for candidate in candidates {
            #expect(candidate.secondaryQuality <= candidate.primaryQuality)
        }
    }

    @Test("The small window's resolution is sacrificed before the frame rate")
    func sacrificesSecondaryResolutionFirst() {
        let candidates = CapturePlanLadder.candidates(quality: .uhd4K, frameRate: .fps60)

        let firstSecondaryDrop = try! #require(
            candidates.firstIndex { $0.secondaryQuality < $0.primaryQuality }
        )
        let firstRateDrop = try! #require(candidates.firstIndex { $0.frameRate != .fps60 })
        let firstPrimaryDrop = try! #require(candidates.firstIndex { $0.primaryQuality != .uhd4K })

        #expect(firstSecondaryDrop < firstRateDrop)
        #expect(firstRateDrop < firstPrimaryDrop)
    }

    @Test("The ladder bottoms out at the cheapest configuration")
    func ladderEndsAtTheFloor() {
        let candidates = CapturePlanLadder.candidates(quality: .uhd4K, frameRate: .fps60)
        let last = try! #require(candidates.last)
        #expect(last.primaryQuality == .hd720)
        #expect(last.secondaryQuality == .hd720)
        #expect(last.frameRate == .fps24)
    }

    @Test("A request already at the floor produces exactly one rung")
    func floorRequestHasSingleRung() {
        let candidates = CapturePlanLadder.candidates(quality: .hd720, frameRate: .fps24)
        #expect(candidates.count == 1)
        #expect(candidates[0].matchesRequest(quality: .hd720, frameRate: .fps24))
    }

    @Test("Every rung is distinct")
    func rungsAreUnique() {
        let candidates = CapturePlanLadder.candidates(quality: .uhd4K, frameRate: .fps60)
        var seen: Set<String> = []
        for candidate in candidates {
            let key = "\(candidate.primaryQuality)-\(candidate.secondaryQuality)-\(candidate.frameRate)"
            #expect(seen.insert(key).inserted, "duplicate rung \(key)")
        }
    }

    @Test("Quality ladders descend to 720p and stop")
    func qualityLadder() {
        #expect(VideoQuality.uhd4K.descendingLadder == [.uhd4K, .hd1080, .hd720])
        #expect(VideoQuality.hd1080.descendingLadder == [.hd1080, .hd720])
        #expect(VideoQuality.hd720.descendingLadder == [.hd720])
        #expect(VideoQuality.hd720.lowerQuality == nil)
    }

    @Test("Frame rate ladders descend to 24 fps and stop")
    func frameRateLadder() {
        #expect(CapturePlanLadder.descendingRates(from: .fps60) == [.fps60, .fps30, .fps24])
        #expect(CapturePlanLadder.descendingRates(from: .fps24) == [.fps24])
    }
}
