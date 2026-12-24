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

    init?(screenStart: Double, screenLength: Double, cameraLength: Double, seconds: Double) {
        guard seconds.isFinite, seconds >= 0.05, screenLength.isFinite, screenLength >= 0.6,
              cameraLength.isFinite, cameraLength >= 0.15 else { return nil }
        // Keep at least the first quarter of a short demonstration visible.
        let budget = screenLength - max(0.3, screenLength * 0.25)
        enter = min(0.30, budget * 0.25)
        hold = min(seconds, 4, budget - enter)
        exit = min(0.32, cameraLength * 0.6)
        begin = screenStart + screenLength - hold - enter
    }
}

@available(iOS 27.0, *)
enum TakeExporter {
    // Camera clips already contain the watermark. The return wipe uses only
    // the screen clip and the first moments of the following camera clip.
    static func join(_ urls: [URL], screen: URL?, gluco: Bool, animated: Bool = false, placement: GlucoPlacement = GlucoPlacement(), coverSeconds: Double = 0, destination: URL) async throws -> TimeInterval {
        let movie = AVMutableComposition()
        guard let video = movie.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let voice = movie.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw CocoaError(.fileWriteUnknown) }
        var instructions: [AVVideoCompositionInstruction] = []
        var cursor = CMTime.zero
        var canvas = CGSize.zero
        var screenStart: TimeInterval = 0
        var screenLength: TimeInterval = 0
        var cover: ReturnCover?
        var followsScreen = false
        for url in urls {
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
            } else if followsScreen {
                cover = ReturnCover(screenStart: screenStart, screenLength: screenLength,
                                    cameraLength: range.duration.seconds, seconds: coverSeconds)
            }
            let step = AVVideoCompositionInstruction.Configuration(
                enablePostProcessing: (url == screen && (gluco || coverSeconds >= 0.05))
                    || (followsScreen && cover != nil),
                layerInstructions: [AVVideoCompositionLayerInstruction(configuration: layer)],
                timeRange: CMTimeRange(start: cursor, duration: range.duration))
            instructions.append(AVVideoCompositionInstruction(configuration: step))
            followsScreen = url == screen
            cursor = cursor + range.duration
        }
        let config = AVVideoComposition.Configuration(
            animationTool: screen != nil && (gluco || cover != nil)
                ? overlays(canvas, gluco: gluco, animated: animated, placement: placement,
                           start: screenStart, length: screenLength, cover: cover) : nil,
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
        return actual.seconds
    }

    private static func overlays(_ size: CGSize, gluco: Bool, animated: Bool, placement: GlucoPlacement,
                                 start: TimeInterval, length: TimeInterval, cover: ReturnCover?) -> AVVideoCompositionCoreAnimationTool? {
        let parent = CALayer()
        parent.frame = CGRect(origin: .zero, size: size)
        let video = CALayer()
        video.frame = parent.bounds
        parent.addSublayer(video)
        if gluco, let image = resource("Gluco") {
            addBadge(to: parent, image: image, animated: animated, placement: placement, start: start, length: length)
        }
        if let cover { addCover(to: parent, timing: cover, gluco: gluco, animated: animated) }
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
                wave.values = frames.map { $0 as Any }
                wave.calculationMode = .discrete
                wave.beginTime = start
                wave.duration = GlucoWave.period
                wave.repeatCount = .greatestFiniteMagnitude
                wave.isRemovedOnCompletion = false
                mark.add(wave, forKey: "returnWave")
            }
            let zoom = CABasicAnimation(keyPath: "transform.scale")
            zoom.fromValue = 0.91
            zoom.toValue = 1.06
            zoom.beginTime = start
            zoom.duration = timing.duration
            zoom.isRemovedOnCompletion = false
            mark.add(zoom, forKey: "gentleZoom")
            card.addSublayer(mark)
        }
        let slide = CAKeyframeAnimation(keyPath: "position.x")
        let middle = w/2
        slide.values = [middle + w + stripe + 2, middle, middle, middle - w - stripe - 2]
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
