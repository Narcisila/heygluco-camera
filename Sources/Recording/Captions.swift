import Foundation
@preconcurrency import Speech
@preconcurrency import AVFoundation
import CoreImage
import CoreText

struct CaptionClip: Identifiable, Sendable {
    let id = UUID()
    let url: URL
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
        request.shouldReportPartialResults = false
        request.contextualStrings = Array(hints.prefix(80))
        request.addsPunctuation = true
        let (events, sink) = AsyncThrowingStream<[CaptionWord], Error>.makeStream()
        let job = recognizer.recognitionTask(with: request) { result, error in
            if let result, result.isFinal {
                let parts = result.bestTranscription.segments.map {
                    CaptionWord(text: $0.substring, time: $0.timestamp, end: $0.timestamp + $0.duration)
                }
                sink.yield(parts)
                sink.finish()
            } else if let error {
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
        for try await words in events { try Task.checkCancellation(); return words }
        throw CancellationError()
    }

    static func transcribe(_ url: URL, duration: Double, local: Bool, hints: [String],
                           progress: @escaping @MainActor @Sendable (Int, Int) -> Void) async throws -> [CaptionCue] {
        guard await authorized() else { throw CaptionProblem("Enable Speech Recognition in iPhone Settings or add captions manually.") }
        let asset = AVURLAsset(url: url)
        let sounds = try await asset.loadTracks(withMediaType: .audio)
        guard !sounds.isEmpty else {
            throw CaptionProblem("No audio track. You can add captions manually.")
        }
        let count = Int(ceil(duration / 45))
        var words: [CaptionWord] = []
        for i in 0..<count {
            try Task.checkCancellation()
            await progress(i + 1, count)
            let start = 45 * Double(i)
            let stop = min(start + 45, duration)
            // Overlap for context. Own a word only in the chunk containing its midpoint.
            let left = max(0, start - 0.7)
            let right = min(duration, stop + 0.7)
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
            defer { try? FileManager.default.removeItem(at: temp) }
            guard let audio = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A)
            else { throw CaptionProblem("Cannot prepare the microphone track.") }
            audio.timeRange = CMTimeRange(start: CMTime(seconds: left, preferredTimescale: 600),
                                          duration: CMTime(seconds: right - left, preferredTimescale: 600))
            try await audio.export(to: temp, as: .m4a)
            try Task.checkCancellation()
            let parts = try await recognize(temp, local: local, hints: hints)
            for part in parts {
                let middle = left + (part.time + part.end) / 2
                guard middle >= start, middle < stop else { continue }
                let time = left + part.time
                if let prev = words.last, time <= prev.time { continue }
                words.append(CaptionWord(text: part.text, time: time, end: left + part.end))
            }
        }
        let result = CaptionCue.group(words, duration: duration)
        guard !result.isEmpty else { throw CaptionProblem("No speech detected. You can enter captions manually.") }
        return result
    }
}

/// Shared by the preview player and final export. Cache only the small transparent
/// caption strips, never the source video. NSCache permits concurrent lookups.
final class CaptionPainter: @unchecked Sendable {
    private let cues: [CaptionCue]
    private let style: CaptionStyle
    private let position: Double
    private let cache = NSCache<NSString, CIImage>()

    init(_ cues: [CaptionCue], style: CaptionStyle, position: Double) {
        self.cues = cues
        self.style = style
        self.position = position
        cache.totalCostLimit = 12 * 1024 * 1024
        cache.countLimit = 18
    }

    func composition(for asset: AVAsset) -> AVVideoComposition {
        AVVideoComposition(asset: asset, applyingCIFiltersWithHandler: { [self] request in
            let image = request.sourceImage
            let time = request.compositionTime.seconds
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
