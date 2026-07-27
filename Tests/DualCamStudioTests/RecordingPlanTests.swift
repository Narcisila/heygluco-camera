import CoreGraphics
import Foundation
import Testing

@testable import DualCamStudio

@Suite("Recording plan")
struct RecordingPlanTests {

    @Test("Portrait rotations produce a portrait frame", arguments: [CGFloat(90), 270])
    func portraitSizing(angle: CGFloat) {
        let plan = RecordingPlan.make(
            quality: .hd1080,
            frameRate: .fps30,
            codec: .hevc,
            rotationAngle: angle,
            saveIndividualStreams: false
        )
        #expect(plan.outputSize == CGSize(width: 1080, height: 1920))
        #expect(plan.outputSize.height > plan.outputSize.width)
    }

    @Test("Landscape rotations produce a landscape frame", arguments: [CGFloat(0), 180])
    func landscapeSizing(angle: CGFloat) {
        let plan = RecordingPlan.make(
            quality: .uhd4K,
            frameRate: .fps30,
            codec: .hevc,
            rotationAngle: angle,
            saveIndividualStreams: false
        )
        #expect(plan.outputSize == CGSize(width: 3840, height: 2160))
    }

    @Test("Angles outside 0–360 normalize rather than falling through", arguments: [
        CGFloat(450), -270, 810,
    ])
    func anglesNormalize(angle: CGFloat) {
        // All of these are 90° in disguise, and must be treated as portrait.
        #expect(RecordingPlan.isPortrait(rotationAngle: angle))
    }

    @Test("The preview aspect matches the file aspect exactly")
    func containerAspectMatchesOutput() {
        let portrait = RecordingPlan.make(
            quality: .hd1080,
            frameRate: .fps30,
            codec: .hevc,
            rotationAngle: 90,
            saveIndividualStreams: false
        )
        #expect(abs(portrait.containerAspect - 9.0 / 16.0) < 0.0001)

        let landscape = RecordingPlan.make(
            quality: .hd1080,
            frameRate: .fps30,
            codec: .hevc,
            rotationAngle: 0,
            saveIndividualStreams: false
        )
        #expect(abs(landscape.containerAspect - 16.0 / 9.0) < 0.0001)
    }

    @Test("Only the merged file is written unless individual streams are asked for")
    func channelSelection() {
        let merged = RecordingPlan.make(
            quality: .hd1080,
            frameRate: .fps30,
            codec: .hevc,
            rotationAngle: 90,
            saveIndividualStreams: false
        )
        #expect(merged.channels == [.merged])
        #expect(merged.includesIndividualStreams == false)

        let all = RecordingPlan.make(
            quality: .hd1080,
            frameRate: .fps30,
            codec: .hevc,
            rotationAngle: 90,
            saveIndividualStreams: true
        )
        #expect(all.channels.count == 3)
        #expect(all.channels.contains(.merged))
        #expect(all.channels.contains(.front))
        #expect(all.channels.contains(.rear))
        #expect(all.includesIndividualStreams)
    }

    @Test("Individual streams multiply the storage cost")
    func bitRateAccounting() {
        let merged = RecordingPlan.make(
            quality: .hd1080, frameRate: .fps30, codec: .hevc,
            rotationAngle: 90, saveIndividualStreams: false
        )
        let all = RecordingPlan.make(
            quality: .hd1080, frameRate: .fps30, codec: .hevc,
            rotationAngle: 90, saveIndividualStreams: true
        )
        #expect(all.totalBitsPerSecond > merged.totalBitsPerSecond)
        #expect(all.totalBitsPerSecond == merged.mergedBitRate + 2 * merged.streamBitRate)
    }

    @Test("Byte estimates are proportional to duration and bit rate")
    func byteEstimates() {
        let plan = RecordingPlan.make(
            quality: .hd1080, frameRate: .fps30, codec: .hevc,
            rotationAngle: 90, saveIndividualStreams: false
        )
        let oneSecond = plan.estimatedBytes(forSeconds: 1)
        let tenSeconds = plan.estimatedBytes(forSeconds: 10)

        #expect(oneSecond == Int64(plan.totalBitsPerSecond / 8))
        #expect(tenSeconds == oneSecond * 10)
        #expect(plan.estimatedBytes(forSeconds: 0) == 0)
    }

    @Test("Higher quality means a higher bit rate")
    func bitRatesIncreaseWithQuality() {
        #expect(VideoQuality.hd720.mergedBitRate < VideoQuality.hd1080.mergedBitRate)
        #expect(VideoQuality.hd1080.mergedBitRate < VideoQuality.uhd4K.mergedBitRate)
        // The composed frame holds two scenes and a hard edge, so it is always
        // allowed more bits than a single raw stream at the same resolution.
        for quality in VideoQuality.allCases {
            #expect(quality.mergedBitRate > quality.streamBitRate)
        }
    }
}

@Suite("Storage estimates")
struct StorageEstimateTests {

    @Test("Estimated bytes track the bit rate")
    func estimatedBytes() {
        // 16 Mbps for 60 seconds = 120 MB.
        let bytes = StorageMonitor.estimatedBytes(seconds: 60, bitsPerSecond: 16_000_000)
        #expect(bytes == 120_000_000)
    }

    @Test("The critical threshold leaves room to finalize the file")
    func thresholdsAreOrdered() {
        // Refusing to *start* below a higher bar than the one that *stops* a
        // recording is what lets an in-flight file still be closed cleanly.
        #expect(StorageMonitor.criticalFreeBytes < StorageMonitor.minimumFreeBytesToRecord)
        #expect(StorageMonitor.criticalFreeBytes > 0)
    }
}
