import AVFoundation
import Foundation
import QuartzCore
import ImageIO

enum TakeGeometry {
    static func fit(_ size: CGSize, transform: CGAffineTransform, into target: CGSize) -> CGAffineTransform {
        let rect = CGRect(origin: .zero, size: size).applying(transform).standardized
        let scale = min(target.width / max(1, rect.width), target.height / max(1, rect.height))
        return transform.concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: target.width / 2 - rect.midX * scale,
                                             y: target.height / 2 - rect.midY * scale))
    }
}

/// Times on the finished movie timeline. Only artwork is animated.
struct ReturnCover {
    let begin: Double
    let enter: Double
    let hold: Double
    let exit: Double
    var duration: Double { enter + hold + exit }

    let reversed: Bool
    init?(screenStart: Double, screenLength: Double, cameraLength: Double, seconds: Double,
          reversed: Bool = false, share: Double = 1) {
        guard seconds.isFinite, seconds >= 0.05, screenLength.isFinite, screenLength >= 0.6,
              cameraLength.isFinite, cameraLength >= 0.15 else { return nil }
        self.reversed = reversed
        let budget = (screenLength - max(0.3, screenLength * 0.25)) * share
        let screenSlide = min(0.30, budget * 0.25)
        let cameraSlide = min(0.32, cameraLength * 0.6)
        enter = reversed ? cameraSlide : screenSlide
        hold = min(seconds, 4, budget - screenSlide)
        exit = reversed ? screenSlide : cameraSlide
        begin = reversed ? screenStart - cameraSlide : screenStart + screenLength - hold - enter
    }

    static func pair(start: Double, length: Double, before: Double, after: Double,
                     first: Double, last: Double) -> [Self] {
        let a = first.isFinite && first >= 0.05 && before >= 0.15 ? min(first, 4) + 0.30 : 0
        let b = last.isFinite && last >= 0.05 && after >= 0.15 ? min(last, 4) + 0.30 : 0
        guard a + b > 0 else { return [] }
        // Split a short clip proportionally and leave its middle uncovered.
        return [
            Self(screenStart: start, screenLength: length, cameraLength: before,
                 seconds: first, reversed: true, share: a / (a + b)),
            Self(screenStart: start, screenLength: length, cameraLength: after,
                 seconds: last, share: b / (a + b))
        ].compactMap { $0 }
    }
}

@available(iOS 27.0, *)
enum TakeExporter {
    // Camera clips already contain their watermark. Both wipes are visual only.
    static func join(_ urls: [URL], screen: URL?, gluco: Bool, animated: Bool = false, placement: GlucoPlacement = GlucoPlacement(), entrySeconds: Double = 0, coverSeconds: Double = 0, destination: URL) async throws -> (duration: TimeInterval, cuts: [TimeInterval], protected: [QuietSpan]) {
        let movie = AVMutableComposition()
        guard let video = movie.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let voice = movie.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw CocoaError(.fileWriteUnknown) }
        var instructions: [AVVideoCompositionInstruction] = []
        var cursor = CMTime.zero
        var cuts: [TimeInterval] = []
        var canvas = CGSize.zero
        var screenStart: TimeInterval = 0
        var screenLength: TimeInterval = 0
        var before = 0.0
        var after = 0.0
        for (index, url) in urls.enumerated() {
            let precedes = index + 1 < urls.count && urls[index + 1] == screen
            let follows = index > 0 && urls[index - 1] == screen
            let asset = AVURLAsset(url: url)
            guard let source = try await asset.loadTracks(withMediaType: .video).first else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let size = try await source.load(.naturalSize)
            let transform = try await source.load(.preferredTransform)
            let range = try await source.load(.timeRange)
            guard range.duration.isNumeric, range.duration > .zero else { throw CocoaError(.fileReadCorruptFile) }
            if canvas == .zero {
                canvas = size.height > size.width ? CGSize(width: 1080, height: 1920) : CGSize(width: 1920, height: 1080)
            }
            if index > 0 { cuts.append(cursor.seconds) }
            try video.insertTimeRange(range, of: source, at: cursor)
            if let mic = try await asset.loadTracks(withMediaType: .audio).first {
                let audio = try await mic.load(.timeRange)
                let overlap = CMTimeRangeGetIntersection(range, otherRange: audio)
                if overlap.duration > .zero {
                    try voice.insertTimeRange(overlap, of: mic, at: cursor + (overlap.start - range.start))
                }
            }
            var layer = AVVideoCompositionLayerInstruction.Configuration(assetTrack: video)
            layer.setTransform(TakeGeometry.fit(size, transform: transform, into: canvas), at: cursor)
            if url == screen {
                screenStart = cursor.seconds
                screenLength = range.duration.seconds
            }
            if precedes { before = range.duration.seconds }
            if follows { after = range.duration.seconds }
            let step = AVVideoCompositionInstruction.Configuration(
                enablePostProcessing: (url == screen && (gluco || entrySeconds >= 0.05 || coverSeconds >= 0.05))
                    || (precedes && entrySeconds >= 0.05) || (follows && coverSeconds >= 0.05),
                layerInstructions: [AVVideoCompositionLayerInstruction(configuration: layer)],
                timeRange: CMTimeRange(start: cursor, duration: range.duration))
            instructions.append(AVVideoCompositionInstruction(configuration: step))
            cursor = cursor + range.duration
        }
        let covers = ReturnCover.pair(start: screenStart, length: screenLength, before: before,
                                      after: after, first: entrySeconds, last: coverSeconds)
        let config = AVVideoComposition.Configuration(
            animationTool: screen != nil && (gluco || !covers.isEmpty)
                ? overlays(canvas, gluco: gluco, animated: animated, placement: placement,
                           start: screenStart, length: screenLength, covers: covers) : nil,
            frameDuration: CMTime(value: 1, timescale: 30),
            instructions: instructions, renderSize: canvas)
        guard let export = AVAssetExportSession(asset: movie, presetName: AVAssetExportPresetHighestQuality)
        else { throw CocoaError(.fileWriteUnknown) }
        export.videoComposition = AVVideoComposition(configuration: config)
        try await export.export(to: destination, as: .mov)
        let result = AVURLAsset(url: destination)
        let actual = try await result.load(.duration)
        let tracks = try await result.loadTracks(withMediaType: .video)
        let sounds = try await result.loadTracks(withMediaType: .audio)
        guard actual.isNumeric, abs(actual.seconds - cursor.seconds) < 0.25,
              !tracks.isEmpty, !sounds.isEmpty else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var protected = covers.map { QuietSpan(start: $0.begin, end: $0.begin + $0.duration) }
        if screen != nil {
            protected.append(QuietSpan(start: screenStart, end: screenStart + screenLength))
        }
        return (actual.seconds, cuts, protected)
    }

    private static func overlays(_ size: CGSize, gluco: Bool, animated: Bool, placement: GlucoPlacement,
                                 start: TimeInterval, length: TimeInterval, covers: [ReturnCover]) -> AVVideoCompositionCoreAnimationTool? {
        let parent = CALayer()
        parent.frame = CGRect(origin: .zero, size: size)
        let video = CALayer()
        video.frame = parent.bounds
        parent.addSublayer(video)
        if gluco, let image = resource("Gluco") {
            addBadge(to: parent, image: image, animated: animated, placement: placement, start: start, length: length)
        }
        for cover in covers { addCover(to: parent, timing: cover, gluco: gluco, animated: animated) }
        return AVVideoCompositionCoreAnimationTool(configuration:
            .init(postProcessingAsVideoLayer: video, containingLayer: parent))
    }

    private static func resource(_ name: String) -> CGImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func addBadge(to parent: CALayer, image: CGImage, animated: Bool,
                                 placement: GlucoPlacement, start: Double, length: Double) {
        let size = parent.bounds.size
        let logo = CALayer()
        let frames: [CGImage] = animated ? GlucoWave.shared.frames : []
        let first = frames.first ?? image
        logo.contents = first
        if !frames.isEmpty {
            let wave = CAKeyframeAnimation(keyPath: "contents")
            wave.values = frames.map { $0 as Any }
            wave.calculationMode = .discrete
            wave.duration = GlucoWave.period
            wave.beginTime = AVCoreAnimationBeginTimeAtZero + start
            wave.repeatCount = .greatestFiniteMagnitude
            wave.isRemovedOnCompletion = false
            logo.add(wave, forKey: "glucoWave")
        }
        logo.frame = placement.rect(in: size, animated: !frames.isEmpty, bottomOrigin: true)
        // The following selfie already has its own badge.
        logo.opacity = 0
        let show = CABasicAnimation(keyPath: "opacity")
        show.fromValue = placement.bounded.opacity
        show.toValue = placement.bounded.opacity
        show.beginTime = AVCoreAnimationBeginTimeAtZero + start
        show.duration = length
        show.fillMode = .removed
        show.isRemovedOnCompletion = false
        logo.add(show, forKey: "screenOnly")
        parent.addSublayer(logo)
    }

    private static func addCover(to parent: CALayer, timing: ReturnCover, gluco: Bool, animated: Bool) {
        let w = parent.bounds.width
        let h = parent.bounds.height
        let edge = min(w, h)
        let stripe = 0.065 * edge
        let card = CALayer()
        card.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        card.position = CGPoint(x: -w, y: h / 2)
        card.backgroundColor = CGColor(red: 1, green: 244.0/255, blue: 232.0/255, alpha: 1)
        let coral = CGColor(red: 1, green: 97.0/255, blue: 61.0/255, alpha: 1)
        let teal = CGColor(red: 28.0/255, green: 175.0/255, blue: 165.0/255, alpha: 1)
        for (x, color) in [(-stripe, coral), (w, teal)] {
            let band = CALayer()
            band.frame = CGRect(x: x, y: 0, width: stripe, height: h)
            band.backgroundColor = color
            card.addSublayer(band)
        }
        let frames: [CGImage] = gluco && animated ? GlucoWave.shared.frames : []
        if let art = frames.first ?? resource(gluco ? "Gluco" : "HeyMark") {
            let mark = CALayer()
            let width = edge * (gluco ? 0.30 : 0.20)
            mark.bounds = CGRect(x: 0, y: 0, width: width,
                                 height: width * CGFloat(art.height) / CGFloat(art.width))
            mark.position = CGPoint(x: w/2, y: h/2)
            mark.contents = art
            let start = AVCoreAnimationBeginTimeAtZero + timing.begin
            if !frames.isEmpty {
                let wave = CAKeyframeAnimation(keyPath: "contents")
                // Reverse only the visible excerpt, including partial loops.
                let samples = max(1, Int(ceil(timing.duration * 30)))
                wave.values = (0..<samples).map { i -> Any in
                    let t = Double(i) / 30
                    return frames[GlucoWave.index(at: timing.reversed ? timing.duration - t : t)]
                }
                wave.keyTimes = (0..<samples).map { NSNumber(value: Double($0) / (30 * timing.duration)) }
                wave.calculationMode = .discrete
                wave.beginTime = start
                wave.duration = timing.duration
                wave.isRemovedOnCompletion = false
                mark.add(wave, forKey: "returnWave")
            }
            let zoom = CABasicAnimation(keyPath: "transform.scale")
            zoom.fromValue = timing.reversed ? 1.06 : 0.91
            zoom.toValue = timing.reversed ? 0.91 : 1.06
            zoom.timingFunction = CAMediaTimingFunction(name: .linear)
            zoom.beginTime = start
            zoom.duration = timing.duration
            zoom.isRemovedOnCompletion = false
            mark.add(zoom, forKey: "gentleZoom")
            card.addSublayer(mark)
        }
        let slide = CAKeyframeAnimation(keyPath: "position.x")
        let middle = w/2
        let offset = (w + stripe + 2) * (timing.reversed ? -1 : 1)
        slide.values = [middle + offset, middle, middle, middle - offset]
        slide.keyTimes = [0, NSNumber(value: timing.enter / timing.duration),
                          NSNumber(value: (timing.enter + timing.hold) / timing.duration), 1]
        let smooth = CAMediaTimingFunction(name: .easeInEaseOut)
        slide.timingFunctions = [smooth, CAMediaTimingFunction(name: .linear), smooth]
        slide.beginTime = AVCoreAnimationBeginTimeAtZero + timing.begin
        slide.duration = timing.duration
        slide.isRemovedOnCompletion = false
        slide.fillMode = .both
        card.add(slide, forKey: "returnSwipe")
        parent.addSublayer(card)
    }
}
