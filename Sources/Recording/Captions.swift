import Foundation
@preconcurrency import Speech
@preconcurrency import AVFoundation
import CoreImage
import CoreText

struct CaptionClip: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    let cuts: [TimeInterval]
    let transcribe: Bool
    let protected: [QuietSpan]
}

struct CaptionWord: Sendable {
    let text: String
    let time: Double
    let end: Double
}

enum CaptionStyle: String, CaseIterable, Sendable {
    case brand = "HeyGluco", minimal = "Minimal", dynamic = "Dynamic"
}

struct CaptionCue: Identifiable, Equatable, Sendable {
    let id = UUID()
    var start: Double
    var end: Double
    var text: String
    var anchors: [Double] = []
    var words: [String] { text.split(whereSeparator: { $0.isWhitespace }).map(String.init) }

    func activeWord(at time: Double) -> Int {
        let n = words.count
        guard n > 0, end > start else { return 0 }
        let fraction = min(1, max(0, (time - start) / (end - start)))
        if anchors.count == n {
            return anchors.lastIndex(where: { $0 <= fraction }) ?? 0
        }
        return min(n - 1, Int(fraction * Double(n)))
    }

    static func group(_ input: [CaptionWord], duration: Double) -> [Self] {
        var result: [Self] = []
        var pending: [CaptionWord] = []
        func flush(_ until: Double) {
            guard let first = pending.first, let last = pending.last else { return }
            defer { pending.removeAll() }
            let end = min(until, duration, max(first.time + 0.35, last.end + 0.12))
            guard end > first.time else { return }
            result.append(Self(start: first.time, end: end, text: pending.map(\.text).joined(separator: " "),
                               anchors: pending.map { ($0.time - first.time) / (end - first.time) }))
        }
        for word in input where word.time >= 0 && word.time < duration && !word.text.isEmpty {
            if let last = pending.last, let first = pending.first {
                let length = pending.reduce(word.text.count) { $0 + $1.text.count + 1 }
                if length > 38 || pending.count >= 8 || word.time - last.end > 0.55 ||
                    word.end - first.time > 3.6 || ".!?".contains(last.text.last ?? " ") {
                    flush(word.time)
                }
            }
            pending.append(word)
        }
        flush(duration)
        return result
    }

    static func valid(_ cues: [Self], duration: Double) -> Bool {
        var edge: Double = 0
        for cue in cues {
            guard cue.start >= edge, cue.end > cue.start, cue.end <= duration + 0.001,
                  !cue.words.isEmpty, cue.text.count <= 64 else { return false }
            edge = cue.end
        }
        return !cues.isEmpty
    }
}

struct CaptionProblem: LocalizedError, Sendable {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

// Speech may revise the current phrase repeatedly. Replace the overlapping
// hypothesis and retain only completed phrases before a genuine pause.
struct CaptionHistory {
    private(set) var words: [CaptionWord] = []

    mutating func accept(_ snapshot: [CaptionWord]) {
        let incoming = snapshot.filter { $0.time.isFinite && $0.end.isFinite && !$0.text.isEmpty }
        guard let first = incoming.first else { return }
        if let prior = words.first, first.time > prior.time + 0.30 {
            words = words.filter { $0.end <= first.time - 0.08 && $0.time < first.time }
        } else {
            words.removeAll(keepingCapacity: true)
        }
        words.append(contentsOf: incoming)
    }
}

struct CaptionWindow {
    let start: Double
    let stop: Double
    let left: Double
    let right: Double

    static func plan(duration: Double, cuts: [Double]) -> [Self] {
        guard duration.isFinite, duration > 0 else { return [] }
        var result: [Self] = []
        var base = 0.0
        for edge in cuts.filter({ $0.isFinite && $0 > 0 && $0 < duration }).sorted() + [duration] {
            guard edge > base else { continue }
            let count = max(1, Int(ceil((edge - base) / 15)))
            let stride = (edge - base) / Double(count)
            for i in 0..<count {
                let start = base + Double(i) * stride
                let stop = i == count - 1 ? edge : base + Double(i + 1) * stride
                result.append(Self(start: start, stop: stop, left: max(base, start - 0.6),
                                   right: min(edge, stop + 0.6)))
            }
            base = edge
        }
        return result
    }

    func positioned(_ parts: [CaptionWord]) -> [CaptionWord] {
        var kept: [CaptionWord] = []
        for part in parts {
            let mid = left + (part.time + part.end) / 2
            guard mid >= start, mid < stop else { continue }
            let t = max(start, left + part.time)
            let end = min(stop, max(t, left + part.end))
            if let previous = kept.last, t <= previous.time {
                // Some recognizers give a single time to several words.
                kept[kept.count - 1] = CaptionWord(text: previous.text + " " + part.text,
                                                   time: previous.time, end: max(previous.end, end))
            } else {
                kept.append(CaptionWord(text: part.text, time: t, end: end))
            }
        }
        return kept
    }
}

struct CaptionReport: Sendable {
    let cues: [CaptionCue]
    let summary: String
}

enum RomanianCaptions {
    static let vocabulary = ["HeyGluco", "Dexcom ONE+", "Dexcom G7", "Omnipod DASH", "Nightscout",
                             "Medtronic", "hipoglicemie", "hiperglicemie", "carbohidrați", "insulină bazală",
                             "glicemie", "Libre", "Loop", "Trio"]
    static func recognizer() -> SFSpeechRecognizer? {
        guard let locale = SFSpeechRecognizer.supportedLocales().first(where: {
            $0.identifier.replacingOccurrences(of: "-", with: "_").lowercased() == "ro_ro"
        }) else { return nil }
        return SFSpeechRecognizer(locale: locale)
    }

    private static func authorized() async -> Bool {
        await withCheckedContinuation { reply in
            SFSpeechRecognizer.requestAuthorization { status in reply.resume(returning: status == .authorized) }
        }
    }

    // Isolate Speech callbacks from UI actors. Pass only value types across queues.
    private static func recognize(_ url: URL, local: Bool, hints: [String]) async throws -> [CaptionWord] {
        guard let recognizer = recognizer(), recognizer.isAvailable,
              !local || recognizer.supportsOnDeviceRecognition else {
            throw CaptionProblem("Romanian speech recognition is unavailable. Try again later or add captions manually.")
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = local
        request.shouldReportPartialResults = true
        request.contextualStrings = Array(hints.prefix(80))
        request.addsPunctuation = true
        let (events, sink) = AsyncThrowingStream<[CaptionWord], Error>.makeStream()
        let job = recognizer.recognitionTask(with: request) { result, error in
            if let result {
                let parts = result.bestTranscription.segments.map {
                    CaptionWord(text: $0.substring, time: $0.timestamp, end: $0.timestamp + $0.duration)
                }
                if !parts.isEmpty { sink.yield(parts) }
                if result.isFinal { sink.finish(); return }
            }
            if let error {
                let ns = error as NSError
                if ns.domain == "kAFAssistantErrorDomain" && ns.code == 1110 {
                    sink.yield([])
                    sink.finish()
                } else { sink.finish(throwing: CaptionProblem(error.localizedDescription)) }
            }
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(90)) } catch { return }
            sink.finish(throwing: CaptionProblem("Speech recognition timed out. Try again."))
        }
        defer { timeout.cancel(); job.cancel(); sink.finish(); withExtendedLifetime(recognizer) {} }
        var transcript = CaptionHistory()
        for try await snapshot in events {
            try Task.checkCancellation()
            transcript.accept(snapshot)
        }
        try Task.checkCancellation()
        return transcript.words
    }

    static func transcribe(_ url: URL, duration: Double, cuts: [TimeInterval], local: Bool, hints: [String],
                           progress: @escaping @MainActor @Sendable (Int, Int) -> Void) async throws -> CaptionReport {
        guard await authorized() else { throw CaptionProblem("Enable Speech Recognition in iPhone Settings or add captions manually.") }
        let asset = AVURLAsset(url: url)
        let sounds = try await asset.loadTracks(withMediaType: .audio)
        guard !sounds.isEmpty else {
            throw CaptionProblem("No audio track. You can add captions manually.")
        }
        let windows = CaptionWindow.plan(duration: duration, cuts: cuts)
        var cues: [CaptionCue] = []
        var empty: [String] = []
        var failed: [String] = []
        var lastFailure: String?
        for (i, window) in windows.enumerated() {
            try Task.checkCancellation()
            await progress(i + 1, windows.count)
            let label = String(format: "%.1f–%.1fs", window.start, window.stop)
            do {
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
                defer { try? FileManager.default.removeItem(at: temp) }
                guard let audio = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A)
                else { throw CaptionProblem("Cannot prepare the microphone track.") }
                audio.timeRange = CMTimeRange(start: CMTime(seconds: window.left, preferredTimescale: 6000),
                                              duration: CMTime(seconds: window.right - window.left, preferredTimescale: 6000))
                try await audio.export(to: temp, as: .m4a)
                try Task.checkCancellation()
                let parts = try await recognize(temp, local: local, hints: hints)
                let group = CaptionCue.group(window.positioned(parts), duration: window.stop)
                if group.isEmpty { empty.append(label) }
                cues.append(contentsOf: group)
            } catch {
                try Task.checkCancellation()
                lastFailure = error.localizedDescription
                failed.append(label)
            }
        }
        guard !cues.isEmpty else {
            throw CaptionProblem(lastFailure ?? "No speech detected. You can enter captions manually.")
        }
        var summary = "Recognized \(cues.count) captions. Review names, numbers and units."
        if !failed.isEmpty { summary += " Failed: " + failed.joined(separator: ", ") }
        if !empty.isEmpty { summary += " No speech recognized: " + empty.joined(separator: ", ") }
        return CaptionReport(cues: cues, summary: summary)
    }
}

/// Shared by the preview player and final export. Cache only the small transparent
/// caption strips, never the source video. NSCache permits concurrent lookups.
final class CaptionPainter: @unchecked Sendable {
    private let cues: [CaptionCue]
    private let style: CaptionStyle
    private let position: Double
    private let product: [ProductLayer]
    private let cache = NSCache<NSString, CIImage>()

    init(_ cues: [CaptionCue], style: CaptionStyle, position: Double, product: [ProductLayer] = []) {
        self.product = product
        self.cues = cues
        self.style = style
        self.position = position
        cache.totalCostLimit = 12 * 1024 * 1024
        cache.countLimit = 18
    }

    func composition(for asset: AVAsset, format: StudioFormat = .original, fill: Bool = false) throws -> AVVideoComposition {
        let render = AVVideoComposition(asset: asset, applyingCIFiltersWithHandler: { [self] request in
            let time = request.compositionTime.seconds
            let frame = format.frame(request.sourceImage, fill: fill)
            let image = product.first(where: { time >= $0.start && time < $0.end })?.apply(frame, time: time) ?? frame
            let rect = image.extent
            guard time.isFinite, let index = index(at: time) else {
                request.finish(with: image, context: nil)
                return
            }
            let cue = cues[index]
            let active = style == .minimal ? -1 : cue.activeWord(at: time)
            let key = "\(index)-\(active)-\(rect.width)-\(rect.height)" as NSString
            let strip: CIImage
            if let cached = cache.object(forKey: key) { strip = cached }
            else {
                guard let rendered = draw(cue.words, active: active, size: rect.size) else {
                    request.finish(with: CaptionProblem("Cannot render the subtitle."))
                    return
                }
                strip = CIImage(cgImage: rendered)
                cache.setObject(strip, forKey: key, cost: rendered.bytesPerRow * rendered.height)
            }
            let x = rect.midX - strip.extent.width / 2
            let y = rect.minY + (rect.height - strip.extent.height) * CGFloat(1 - position)
            let badge = strip.transformed(by: CGAffineTransform(translationX: x.rounded(), y: y.rounded()))
            request.finish(with: badge.composited(over: image).cropped(to: rect), context: nil)
        })
        guard let size = format.size else { return render }
        guard let resized = render.mutableCopy() as? AVMutableVideoComposition else {
            throw CaptionProblem("Cannot change video size.")
        }
        resized.renderSize = size
        return resized
    }

    private func index(at time: Double) -> Int? {
        var lo = 0, hi = cues.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if cues[mid].start <= time { lo = mid + 1 } else { hi = mid }
        }
        guard lo > 0, time < cues[lo - 1].end else { return nil }
        return lo - 1
    }

    private func draw(_ words: [String], active: Int, size: CGSize) -> CGImage? {
        guard !words.isEmpty else { return nil }
        let edge = min(size.width, size.height)
        let limit = min(size.width * 0.84, edge * 1.36)
        let white = CGColor(gray: 1, alpha: 1)
        let black = CGColor(gray: 0.04, alpha: 1)
        let coral = CGColor(red: 1, green: 97.0/255, blue: 61.0/255, alpha: 1)
        func line(_ word: String, _ points: CGFloat, _ bold: Bool, _ color: CGColor) -> CTLine {
            let font = CTFontCreateWithName((bold ? "InstrumentSans-Bold" : "InstrumentSans-SemiBold") as CFString, points, nil)
            let string = NSAttributedString(string: word, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
            ])
            return CTLineCreateWithAttributedString(string)
        }
        let units: [CGFloat] = words.map { word in
            let bold = CTLineGetTypographicBounds(line(word, 100, true, white), nil, nil, nil)
            let medium = CTLineGetTypographicBounds(line(word, 100, false, white), nil, nil, nil)
            return CGFloat(max(bold, medium)) / 100
        }
        func span(_ range: Range<Int>) -> CGFloat {
            units[range].reduce(0, +) + 0.32 * CGFloat(max(0, range.count - 1))
        }
        let full = 0..<words.count
        var rows = [full]
        let normal = edge * 0.057
        if span(full) * normal > limit && words.count > 1 {
            var best = CGFloat.infinity
            for cut in 1..<words.count {
                let left = 0..<cut, right = cut..<words.count
                let score = max(span(left), span(right))
                if score < best { rows = [left, right]; best = score }
            }
        }
        let widest = max(1, rows.map { span($0) }.max() ?? 1)
        let font = min(normal, limit / widest)
        let w = ceil((widest + 1.05) * font)
        let h = ceil((CGFloat(rows.count) * 1.48 + 0.42) * font)
        guard let ctx = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        func fill(_ rect: CGRect, _ radius: CGFloat, _ color: CGColor) {
            ctx.setFillColor(color)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
        }
        if style != .minimal {
            fill(CGRect(x: 0, y: 0, width: w, height: h), font * 0.53, CGColor(gray: 0.045, alpha: 0.9))
        } else {
            ctx.setShadow(offset: CGSize(width: 0, height: -font * 0.04), blur: font * 0.10, color: black)
        }
        ctx.textMatrix = .identity
        for (row, range) in rows.enumerated() {
            var x = (w - span(range) * font) / 2
            let y = h - (1.28 + CGFloat(row) * 1.48) * font
            for i in range {
                let width = units[i] * font
                defer { x += width + 0.32 * font }
                if style == .dynamic && i > active { continue }
                let marked = i == active
                if marked && style == .brand {
                    fill(CGRect(x: x - font * 0.12, y: y - font * 0.33, width: width + font * 0.24,
                                height: font * 1.32), font * 0.23, coral)
                }
                let color = marked ? (style == .brand ? black : coral) : white
                let glyphs = line(words[i], font, marked, color)
                ctx.textPosition = CGPoint(x: x, y: y)
                if style == .minimal {
                    ctx.setLineWidth(font * 0.07)
                    ctx.setStrokeColor(black)
                    ctx.setTextDrawingMode(.fillStroke)
                }
                CTLineDraw(glyphs, ctx)
            }
        }
        return ctx.makeImage()
    }
}

struct ProductLayer: Sendable {
    let bitmap: CGImage
    let start: Double
    let end: Double
    let position: Double

    let scale: Double
    let fade: Bool

    func apply(_ original: CIImage, time: Double) -> CIImage {
        guard time >= start && time < end else { return original }
        let rect = original.extent
        let ratio = scale * min(rect.width * 0.9, rect.height * 0.97) / CGFloat(bitmap.width)
        var badge = CIImage(cgImage: bitmap).transformed(by: .init(scaleX: ratio, y: ratio))
        let ramp = min(0.26, (end - start) / 3)
        let entering = min(1.0, (time - start) / ramp)
        let leaving = min(1.0, (end - time) / ramp)
        var x = rect.midX - badge.extent.width / 2
        if fade {
            let alpha = min(entering, leaving)
            badge = badge.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)
            ])
        } else {
            let shift = pow(1.0 - entering, 3.0) - pow(1.0 - leaving, 3.0)
            x += rect.width * shift
        }
        let y = rect.minY + (rect.height - badge.extent.height) * (1 - position)
        return badge.transformed(by: .init(translationX: x.rounded(), y: y.rounded()))
            .composited(over: original).cropped(to: rect)
    }
}

enum StudioFormat: String, CaseIterable, Sendable {
    case original = "Original", portrait = "9:16", landscape = "16:9", square = "1:1", feed = "4:5"

    var size: CGSize? {
        switch self {
        case .original: return nil
        case .portrait: return CGSize(width: 1080, height: 1920)
        case .landscape: return CGSize(width: 1920, height: 1080)
        case .square: return CGSize(width: 1080, height: 1080)
        case .feed: return CGSize(width: 1080, height: 1350)
        }
    }

    func frame(_ input: CIImage, fill: Bool) -> CIImage {
        guard let size, input.extent.width > 0, input.extent.height > 0 else { return input }
        let target = CGRect(origin: .zero, size: size)
        let x = size.width / input.extent.width
        let y = size.height / input.extent.height
        func centered(_ scale: CGFloat) -> CIImage {
            input.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                tx: target.midX - input.extent.midX * scale, ty: target.midY - input.extent.midY * scale))
        }
        let full = centered(max(x, y)).cropped(to: target)
        if fill || abs(x - y) < 0.00001 { return full }
        let backdrop = full.clampedToExtent().applyingGaussianBlur(sigma: 28).cropped(to: target)
            .applyingFilter("CIExposureAdjust", parameters: ["inputEV": -1.2])
        return centered(min(x, y)).composited(over: backdrop).cropped(to: target)
    }
}

enum StudioSRT {
    static func stamp(_ ms: Int) -> String {
        String(format: "%02d:%02d:%02d,%03d", ms / 3600000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
    }

    static func encode(_ cues: [CaptionCue]) -> String {
        cues.enumerated().map { index, cue in
            let start = Int((cue.start * 1000).rounded())
            let end = max(start + 1, Int((cue.end * 1000).rounded()))
            let text = cue.text.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
            return "\(index + 1)\r\n\(stamp(start)) --> \(stamp(end))\r\n\(text)\r\n\r\n"
        }.joined()
    }
}

enum SilenceMode: String, CaseIterable {
    case natural = "Natural", balanced = "Balanced", dynamic = "Dynamic", custom = "Custom"
    var minimum: Double {
        switch self {
        case .natural: return 2
        case .balanced: return 1
        case .dynamic: return 0.6
        case .custom: return 1
        }
    }
}

struct QuietSpan: Equatable, Sendable, Identifiable {
    let start: Double
    let end: Double
    var id: Double { start }
    var length: Double { end - start }
}

struct SilenceEdit: Equatable, Sendable {
    var cuts: [QuietSpan] = []
    var removed: Double { cuts.reduce(0) { $0 + $1.length } }

    // Times kept in the editor are always on the original timeline.
    func output(_ time: Double) -> Double {
        var result = time
        for cut in cuts {
            if time <= cut.start { break }
            result -= min(time, cut.end) - cut.start
        }
        return max(0, result)
    }

    func source(_ time: Double) -> Double {
        var result = time
        for cut in cuts {
            if result + 0.000001 < cut.start { break }
            result += cut.length
        }
        return result
    }

    func captions(_ cues: [CaptionCue]) -> [CaptionCue] {
        guard !cuts.isEmpty else { return cues }
        return cues.compactMap { cue in
            var copy = cue
            copy.start = output(cue.start)
            copy.end = output(cue.end)
            let length = copy.end - copy.start
            guard length > 0.001 else { return nil }
            copy.anchors = cue.anchors.map { fraction in
                let t = cue.start + fraction * (cue.end - cue.start)
                return min(1, max(0, (output(t) - copy.start) / length))
            }
            return copy
        }
    }

    static func proposals(_ quiet: [QuietSpan], minimum: Double, padding: Double,
                          protected: [QuietSpan]) -> [QuietSpan] {
        let blocks = protected.sorted { $0.start < $1.start }
        var result: [QuietSpan] = []
        func propose(_ a: Double, _ b: Double) {
            guard b - a >= minimum else { return }
            let start = ceil((a + padding) * 600) / 600
            let end = floor((b - padding) * 600) / 600
            if end - start >= 0.1 { result.append(QuietSpan(start: start, end: end)) }
        }
        for span in quiet {
            var edge = span.start
            for block in blocks {
                if block.start >= span.end { break }
                if block.end <= edge { continue }
                propose(edge, block.start)
                edge = max(edge, block.end)
            }
            propose(edge, span.end)
        }
        return result
    }

    func asset(_ url: URL, duration: Double) throws -> AVAsset {
        let original = AVURLAsset(url: url)
        guard !cuts.isEmpty else { return original }
        let movie = AVMutableComposition()
        let full = CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 60000))
        try movie.insertTimeRange(full, of: original, at: .zero)
        if let sourceTrack = original.tracks(withMediaType: .video).first,
           let track = movie.tracks(withMediaType: .video).first as? AVMutableCompositionTrack {
            track.preferredTransform = sourceTrack.preferredTransform
        }
        for cut in cuts.reversed() {
            movie.removeTimeRange(CMTimeRange(start: CMTime(seconds: cut.start, preferredTimescale: 600),
                                              end: CMTime(seconds: cut.end, preferredTimescale: 600)))
        }
        return movie
    }
}

enum QuietAudio {
    static func scan(_ url: URL, duration: Double, db: Double) async throws -> [QuietSpan] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw CaptionProblem("No audio track. Original unchanged.")
        }
        return try read(asset, track: track, duration: duration, db: db)
    }

    private static func read(_ asset: AVAsset, track: AVAssetTrack, duration: Double, db: Double) throws -> [QuietSpan] {
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let stream = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        guard reader.canAdd(stream) else { throw CaptionProblem("Cannot decode this audio track.") }
        reader.add(stream)
        guard reader.startReading() else { throw CaptionProblem("Cannot start audio analysis.") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        let limit = 32768.0 * pow(10.0, db / 20)
        var spans: [QuietSpan] = []
        var active = 0.0
        var samples = [Int16](repeating: 0, count: 2048)
        while let sample = stream.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(sample),
                  let format = CMSampleBufferGetFormatDescription(sample),
                  let info = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                  info.mSampleRate > 0, info.mChannelsPerFrame > 0 else {
                throw CaptionProblem("Unsupported audio format.")
            }
            let channels = Int(info.mChannelsPerFrame)
            let frames = CMSampleBufferGetNumSamples(sample)
            let origin = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard origin.isFinite, frames > 0 else { continue }
            let step = max(1, Int(info.mSampleRate / 50))
            for offset in stride(from: 0, to: frames, by: step) {
                let count = min(step, frames - offset)
                let n = count * channels
                if samples.count < n { samples = Array(repeating: 0, count: n) }
                let status = samples.withUnsafeMutableBytes { raw -> OSStatus in
                    CMBlockBufferCopyDataBytes(block, atOffset: offset * channels * 2,
                                               dataLength: n * 2, destination: raw.baseAddress!)
                }
                guard status == 0 else { throw CaptionProblem("Cannot read microphone samples.") }
                var energy = 0.0
                var peak = 0.0
                for i in 0..<n {
                    let v = Double(samples[i])
                    energy += v * v
                    peak = max(peak, abs(v))
                }
                let a = max(0, origin + Double(offset) / info.mSampleRate)
                let b = min(duration, origin + Double(offset + count) / info.mSampleRate)
                guard b > a else { continue }
                if energy >= limit * limit * Double(n) || peak > limit * 5 {
                    active += b - a
                } else if let last = spans.last, abs(last.end - a) < 0.0001 {
                    spans[spans.count - 1] = QuietSpan(start: last.start, end: b)
                } else {
                    spans.append(QuietSpan(start: a, end: b))
                }
            }
        }
        guard reader.status == .completed else { throw CaptionProblem("Audio scan incomplete. Try again.") }
        guard active >= 0.25 else { throw CaptionProblem("Too little audible audio to trim safely. Try a lower threshold.") }
        return spans.filter { $0.length >= 0.5 }
    }
}
