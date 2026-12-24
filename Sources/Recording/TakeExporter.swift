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

@available(iOS 27.0, *)
enum TakeExporter {
    // All camera clips already contain the optional watermark. Enable the
    // postprocessing pass exclusively on the screen instruction.
    static func join(_ urls: [URL], screen: URL?, gluco: Bool, destination: URL) async throws -> TimeInterval {
        let movie = AVMutableComposition()
        guard let video = movie.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let voice = movie.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw CocoaError(.fileWriteUnknown) }
        var instructions: [AVVideoCompositionInstruction] = []
        var cursor = CMTime.zero
        var canvas = CGSize.zero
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
            let step = AVVideoCompositionInstruction.Configuration(
                enablePostProcessing: url == screen && gluco,
                layerInstructions: [AVVideoCompositionLayerInstruction(configuration: layer)],
                timeRange: CMTimeRange(start: cursor, duration: range.duration))
            instructions.append(AVVideoCompositionInstruction(configuration: step))
            cursor = cursor + range.duration
        }
        let config = AVVideoComposition.Configuration(
            animationTool: gluco && screen != nil ? mascot(canvas) : nil,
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

    private static func mascot(_ size: CGSize) -> AVVideoCompositionCoreAnimationTool? {
        guard let url = Bundle.main.url(forResource: "Gluco", withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let parent = CALayer()
        parent.frame = CGRect(origin: .zero, size: size)
        let video = CALayer()
        video.frame = parent.bounds
        parent.addSublayer(video)
        let logo = CALayer()
        let edge = min(size.width, size.height)
        let width = edge * LayoutMetrics.glucoWidth
        let inset = edge * LayoutMetrics.glucoInset
        logo.contents = image
        logo.frame = CGRect(x: size.width - width - inset, y: inset, width: width,
                            height: width * CGFloat(image.height) / CGFloat(image.width))
        parent.addSublayer(logo)
        return AVVideoCompositionCoreAnimationTool(configuration:
            .init(postProcessingAsVideoLayer: video, containingLayer: parent))
    }
}
