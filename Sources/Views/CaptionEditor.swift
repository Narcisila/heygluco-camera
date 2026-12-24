import SwiftUI
import AVKit
import UniformTypeIdentifiers
import CoreImage
@preconcurrency import Speech

@MainActor
struct CaptionEditor: View {
    let clip: CaptionClip
    let close: () -> Void
    @AppStorage("smart.editor") private var smart = false
    @State private var silence = SilenceEdit()
    @State private var playingEdit = SilenceEdit()
    @State private var savedEdit = SilenceEdit()
    @State private var quiet: [QuietSpan]?
    @State private var keep = Set<Double>()
    @State private var mode = SilenceMode.balanced
    @State private var minimum = 1.0
    @State private var threshold = -42.0
    @State private var padding = 0.18
    @AppStorage("social.editor") private var social = false
    @AppStorage("social.guide") private var guide = StudioGuide.reels
    @State private var format = StudioFormat.original
    @State private var fill = false
    @State private var savedFormat = StudioFormat.original
    @State private var savedFill = false
    @State private var aspect: CGFloat = 0
    @State private var originalAspect: CGFloat = 0
    @State private var outputFile: StudioDocument?
    @State private var showingFile = false
    @AppStorage("product.editor") private var productEditor = false
    @State private var shopLoading = false
    @State private var card = ProductDeck()
    @State private var savedCard: ProductDeck?
    @State private var player = AVPlayer()
    @State private var duration = 0.0
    @State private var cues: [CaptionCue] = []
    @State private var status = "Loading original…"
    @State private var work: Task<Void, Never>?
    @State private var showChoice = false
    @State private var confirmClose = false
    @State private var saving = false
    @State private var progress = ""
    @State private var exported: [CaptionCue]?
    @AppStorage("caption.style") private var style = CaptionStyle.brand
    @AppStorage("caption.position") private var position = 0.72
    @AppStorage("caption.vocabulary") private var extra = ""
    @Environment(\.verticalSizeClass) private var heightClass

    private var valid: Bool {
        guard !shopLoading, duration > 0, !card.enabled || card.valid(duration) else { return false }
        return cues.isEmpty ? (card.enabled || social || smart) : CaptionCue.valid(cues, duration: duration)
    }
    private var local: Bool { RomanianCaptions.recognizer()?.supportsOnDeviceRecognition == true }
    private var busy: Bool { work != nil }

    var body: some View {
        NavigationStack {
            Group {
                if heightClass == .compact {
                    HStack(spacing: 0) { video; controls }
                } else {
                    VStack(spacing: 0) { video.frame(height: 228); controls }
                }
            }
            .navigationTitle(smart ? "Smart Editing" : social ? "Social Media Studio" : "Edit Captions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        if silence == savedEdit && format == savedFormat && fill == savedFill && (cues.isEmpty || exported == cues) && (savedCard == card || (savedCard == nil && !card.enabled)) { close() } else { confirmClose = true }
                    }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Export Video") { export() }.disabled(busy || !valid || outdatedCuts)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { dismissKeyboard() }
                }
            }
            .confirmationDialog("Generate Romanian captions?", isPresented: $showChoice, titleVisibility: .visible) {
                if local { Button("On this iPhone") { generate(localOnly: true) } }
                Button("Allow Apple speech processing") { generate(localOnly: false) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Apple speech processing may send audio to Apple. On-device recognition is offered only when supported. A successful new transcription replaces your edits.")
            }
            .confirmationDialog("Close without exporting these edits?", isPresented: $confirmClose, titleVisibility: .visible) {
                Button("Discard edits", role: .destructive) { close() }
                Button("Keep editing", role: .cancel) {}
            } message: { Text("The original is already saved in Photos.") }
        }
        .tint(Theme.teal)
        .interactiveDismissDisabled()
        .fileExporter(isPresented: $showingFile, document: outputFile,
                      contentType: outputFile?.kind ?? .data,
                      defaultFilename: outputFile?.name ?? "HeyGluco") { result in
            switch result {
            case .success: status = "File saved."
            case .failure(let error): status = error.localizedDescription
            }
            outputFile = nil
        }
        .task {
            do {
                let asset = AVURLAsset(url: clip.url)
                let length = try await asset.load(.duration)
                guard length.isNumeric, length.seconds > 0 else { throw CaptionProblem("Invalid clip duration.") }
                if let track = try await asset.loadTracks(withMediaType: .video).first {
                    let size = try await track.load(.naturalSize)
                    let transform = try await track.load(.preferredTransform)
                    let bounds = CGRect(origin: .zero, size: size).applying(transform)
                    if bounds.height > 0 { aspect = bounds.width / bounds.height }
                }
                originalAspect = aspect
                duration = length.seconds
                player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
                status = "Original saved in Photos. Review names, numbers and units before export."
                if !clip.transcribe { status = "Original saved. Preview your edits before export." }
                else if !local {
                    status = "On-device Romanian is unavailable. Tap Generate for Apple processing, or add captions manually. Original saved in Photos."
                } else if SFSpeechRecognizer.authorizationStatus() != .denied {
                    generate(localOnly: true)
                }
            } catch { status = error.localizedDescription }
        }
        .onDisappear { player.pause(); player.replaceCurrentItem(with: nil); work?.cancel() }
    }

    private var video: some View {
        VideoPlayer(player: player)
            .background(Color.black)
            .frame(maxWidth: .infinity)
            .overlay {
                if social && aspect > 0 {
                    StudioGuideView(guide: guide).aspectRatio(aspect, contentMode: .fit)
                }
            }
    }

    private var controls: some View {
        List {
            Section {
                if busy {
                    HStack {
                        ProgressView()
                        Text(progress).font(.footnote)
                        Spacer()
                        if !saving { Button("Cancel") { work?.cancel() }.buttonStyle(.borderless) }
                    }
                } else {
                    Text(status).font(.footnote).foregroundStyle(Theme.cream)
                    HStack {
                        Button(cues.isEmpty ? "Generate · RO" : "Regenerate · RO") {
                            player.pause()
                            showChoice = true
                        }
                        Spacer()
                        Button("Preview") { preview(from: 0) }.disabled(!valid)
                    }.buttonStyle(.borderless).disabled(duration <= 0)
                }
            }
            Group {
                if smart && duration > 0 { silenceControls.disabled(shopLoading) }
                if social && duration > 0 { studioControls.disabled(shopLoading || outdatedCuts) }
                if productEditor && duration > 0 {
                    DeckPanel(deck: $card, loading: $shopLoading, duration: duration, playhead: { playheadTime }) {
                        preview(from: card.scheduled.first?.start ?? 0)
                    }
                }
                Section("Appearance") {
                    Picker("Style", selection: $style) {
                        ForEach(CaptionStyle.allCases, id: \.rawValue) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }.pickerStyle(.segmented)
                    HStack {
                        Text("Top").font(.caption)
                        Slider(value: $position, in: 0.04...0.96, step: 0.01)
                            .accessibilityLabel("Vertical position")
                        Text("Bottom").font(.caption)
                    }
                    Text("Instrument Sans • Tap Preview to apply edits.")
                        .font(.custom("InstrumentSans-Regular", size: 14)).foregroundStyle(.secondary)
                }
                Section {
                    DisclosureGroup("HeyGluco Dictionary") {
                        Text(RomanianCaptions.vocabulary.joined(separator: " · ")).font(.footnote)
                        TextField("Add terms, separated by commas", text: $extra, axis: .vertical)
                            .font(.custom("InstrumentSans-Regular", size: 16))
                        Text("Hints for the next transcription. Keep private information out of this list.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button("Add at playhead", systemImage: "plus.circle") { add() }.disabled(duration <= 0)
                    if !cues.isEmpty && !CaptionCue.valid(cues, duration: duration) {
                        Text("Check empty captions, text over 64 characters, overlapping times and clip limits.")
                            .font(.footnote).foregroundStyle(Theme.recordRed)
                    }
                    ForEach($cues) { $cue in
                        CaptionRow(cue: $cue, duration: duration) {
                            if valid { preview(from: cue.start) }
                            else { player.seek(to: CMTime(seconds: playingEdit.output(cue.start), preferredTimescale: 600)) }
                        }
                    }
                    .onDelete { offsets in cues.remove(atOffsets: offsets) }
                } header: {
                    Text("Romanian · \(cues.count) segments")
                } footer: {
                    Text("Swipe left to delete. Tap a timestamp to play. Times are in seconds. Export saves a separate copy with your edits.")
                }
            }.disabled(busy)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func add() {
        player.pause()
        let current = playheadTime
        let start = current.isFinite ? max(0, current) : 0
        let next = cues.firstIndex { $0.start >= start } ?? cues.count
        let end = min(start + 2.5, next < cues.count ? cues[next].start : duration)
        guard end - start >= 0.1, next == 0 || cues[next - 1].end <= start else {
            status = "Move the player to an empty interval of at least 0.1 seconds."
            return
        }
        cues.insert(CaptionCue(start: start, end: end, text: ""), at: next)
        status = "Enter the new caption in the segment list."
    }

    private func generate(localOnly: Bool) {
        guard !busy else { return }
        player.pause()
        let hints = RomanianCaptions.vocabulary + extra.split(separator: ",").map {
            String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        }.filter { !$0.isEmpty }
        progress = "Preparing Romanian audio…"
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let output = try await RomanianCaptions.transcribe(clip.url, duration: duration, cuts: clip.cuts, local: localOnly, hints: hints) { i, total in
                    progress = "Transcribing \(i) / \(total)…"
                }
                try Task.checkCancellation()
                cues = output.cues
                status = output.summary
                preview(from: 0, play: false)
            } catch {
                status = Task.isCancelled ? "Transcription cancelled." : error.localizedDescription
            }
        }
    }

    private func preview(from time: Double, play: Bool = true) {
        dismissKeyboard()
        player.pause()
        let asset: AVAsset
        do { asset = try silence.asset(clip.url, duration: duration) }
        catch { status = error.localizedDescription; return }
        let item = AVPlayerItem(asset: asset)
        do { item.videoComposition = try composition(asset) }
        catch { status = error.localizedDescription; return }
        if let size = item.videoComposition?.renderSize, size.height > 0 { aspect = size.width / size.height }
        playingEdit = silence
        player.replaceCurrentItem(with: item)
        player.seek(to: CMTime(seconds: silence.output(time), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        if play { player.play() }
    }

    private func composition(_ asset: AVAsset) throws -> AVVideoComposition {
        var product: [ProductLayer] = []
        if card.enabled {
            guard card.valid(duration) else { throw CaptionProblem("Check product details and timing.") }
            let entries = card.scheduled.compactMap { entry -> ShopCard? in
                var timed = entry
                timed.start = silence.output(entry.start)
                timed.end = silence.output(entry.end)
                return timed.end - timed.start > 0.001 ? timed : nil
            }
            guard entries.count == card.scheduled.count else {
                throw CaptionProblem("A product is inside a removed pause. Keep that pause or change product timing.")
            }
            for (index, entry) in entries.enumerated() {
                let renderer = ImageRenderer(content: ShopBanner(card: entry, number: index, total: entries.count))
                renderer.scale = 3
                guard let image = renderer.cgImage else { throw CaptionProblem("Cannot render the product card.") }
                product.append(ProductLayer(bitmap: image, start: entry.start, end: entry.end,
                                            position: entry.position, scale: card.scale, fade: card.fade))
            }
        }
        let timedCues = silence.captions(cues)
        guard timedCues.count == cues.count else {
            throw CaptionProblem("A caption is inside a removed pause. Keep that pause or adjust its timing.")
        }
        return try CaptionPainter(timedCues, style: style, position: position, product: product).composition(for: asset, format: format, fill: fill)
    }

    private func export() {
        guard valid, !busy else { return }
        player.pause()
        dismissKeyboard()
        progress = "Exporting video…"
        work = Task { @MainActor in
            let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
            defer { try? FileManager.default.removeItem(at: output); saving = false; work = nil }
            do {
                let asset = try silence.asset(clip.url, duration: duration)
                guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality)
                else { throw CaptionProblem("Cannot open the video exporter.") }
                session.videoComposition = try composition(asset)
                try await session.export(to: output, as: .mov)
                try Task.checkCancellation()
                let result = AVURLAsset(url: output)
                let length = try await result.load(.duration)
                let videos = try await result.loadTracks(withMediaType: .video)
                let originalSound = try await AVURLAsset(url: clip.url).loadTracks(withMediaType: .audio)
                let sounds = try await result.loadTracks(withMediaType: .audio)
                guard abs(length.seconds - (duration - silence.removed)) < 0.25, !videos.isEmpty,
                      originalSound.isEmpty || !sounds.isEmpty else { throw CaptionProblem("The exported file is incomplete.") }
                try Task.checkCancellation()
                if let expected = format.size, let track = videos.first {
                    let actual = try await track.load(.naturalSize)
                    let transform = try await track.load(.preferredTransform)
                    let bounds = CGRect(origin: .zero, size: actual).applying(transform)
                    guard abs(bounds.width - expected.width) < 1, abs(bounds.height - expected.height) < 1 else {
                        throw CaptionProblem("Unexpected video size. Try Original or another format.")
                    }
                }
                try Task.checkCancellation()
                saving = true
                try await PhotoLibraryService().save(videoAt: output)
                exported = cues
                savedCard = card
                savedEdit = silence
                savedFormat = format
                savedFill = fill
                status = "Edited copy saved in Photos. Your original is unchanged."
            } catch { status = Task.isCancelled ? "Export cancelled." : error.localizedDescription }
        }
    }
}

private struct CaptionRow: View {
    @Binding var cue: CaptionCue
    let duration: Double
    let play: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(action: play) {
                    Label(String(format: "%.2f – %.2f", cue.start, cue.end), systemImage: "play.circle.fill")
                }.buttonStyle(.borderless)
                Spacer()
                Text("\(cue.text.count)/64").foregroundStyle(cue.text.count > 64 ? Theme.recordRed : Color.secondary)
            }.font(.caption.monospacedDigit())
            TextField("Caption", text: $cue.text, axis: .vertical)
                .font(.custom("InstrumentSans-Regular", size: 19))
                .lineLimit(1...5)
            DisclosureGroup("Timing") {
                Stepper(String(format: "Start  %.2f", cue.start), onIncrement: {
                    cue.start = max(0, min(cue.end - 0.05, cue.start + 0.1))
                }, onDecrement: { cue.start = max(0, cue.start - 0.1) })
                Stepper(String(format: "End  %.2f", cue.end), onIncrement: {
                    cue.end = min(duration, cue.end + 0.1)
                }, onDecrement: { cue.end = min(duration, max(cue.start + 0.05, cue.end - 0.1)) })
            }.font(.subheadline)
        }.padding(.vertical, 4)
    }
}

struct ShopCard: Equatable {
    let id = UUID()
    var name = ""
    var price = ""
    var link = ""
    var photo: Data?
    var qr = false
    var start = 0.0
    var end = 0.0
    var position = 0.13

    static func trusted(_ raw: String) -> URL? {
        guard let url = URL(string: raw), url.scheme == "https",
              let host = url.host?.lowercased(), ["heygluco.ro", "www.heygluco.ro"].contains(host),
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        return url
    }

    func valid(_ duration: Double) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        start >= 0 && end <= duration && end > start &&
        (!qr || (Self.trusted(link) != nil && link.utf8.count <= 200))
    }
}

private struct ShopItem: Decodable, Identifiable {
    struct Photo: Decodable { let thumbnail: String?; let src: String? }
    struct Prices: Decodable {
        let price: String?
        let currency_minor_unit: Int?
        let currency_code: String?
    }
    let id: Int
    let name: String
    let permalink: String
    let type: String?
    let prices: Prices?
    let images: [Photo]?

    var title: String {
        name.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#8211;", with: "–")
            .replacingOccurrences(of: "&#038;", with: "&")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    var amount: String {
        guard type == "simple", let p = prices, p.currency_code == "RON",
              let digits = p.currency_minor_unit, (0...4).contains(digits),
              let raw = p.price, let value = Int(raw), value > 0 else { return "" }
        let number = Double(value) / pow(10.0, Double(digits))
        return String(format: "%.*f", Int32(digits), number).replacingOccurrences(of: ".", with: ",") + " lei"
    }
}

private struct ShopBanner: View {
    let card: ShopCard
    var number = 0
    var total = 1

    private var code: CGImage? {
        guard card.qr, ShopCard.trusted(card.link) != nil, card.link.utf8.count <= 200,
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(card.link.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let image = output.transformed(by: .init(scaleX: 6, y: 6))
        return CIContext().createCGImage(image, from: image.extent)
    }

    var body: some View {
        HStack(spacing: 9) {
            if let data = card.photo, let photo = UIImage(data: data) {
                Image(uiImage: photo).resizable().scaledToFit()
                    .frame(width: 66, height: 78).background(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("heygluco.ro").font(.custom("InstrumentSans-Bold", fixedSize: 13))
                    .foregroundStyle(Color(red: 0.01, green: 0.36, blue: 0.34))
                Text(card.name.isEmpty ? "Product name" : card.name)
                    .font(.custom("InstrumentSans-SemiBold", fixedSize: 17))
                    .lineLimit(3).minimumScaleFactor(0.7)
                if !card.price.isEmpty {
                    Text(card.price).font(.custom("InstrumentSans-Bold", fixedSize: 17))
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .padding(.horizontal, 8).padding(.vertical, 1)
                        .background(Color(red: 1, green: 0.38, blue: 0.24), in: Capsule())
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let code {
                Image(decorative: code, scale: 1).interpolation(.none).resizable()
                    .frame(width: 80, height: 80).padding(10).background(.white)
            }
        }
        .foregroundStyle(.black).padding(.horizontal, 12)
        .frame(width: 390, height: 134)
        .overlay(alignment: .bottom) {
            if total > 1 {
                HStack(spacing: 4) {
                    ForEach(0..<total, id: \.self) { i in
                        Circle().fill(i == number ? Theme.teal : Color.black.opacity(0.23))
                            .frame(width: 6, height: 6)
                    }
                }.padding(.bottom, 5)
            }
        }
        .background(Theme.cream, in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct ShopPanel: View {
    @Binding var card: ShopCard
    @Binding var loading: Bool
    let duration: Double
    let playhead: () -> Double
    let automatic: Bool
    let number: Int
    let total: Int
    @State private var query = ""
    @State private var results: [ShopItem] = []
    @State private var message = ""
    @State private var job: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            search
            fields
            timing
        }
        .buttonStyle(.borderless)
        .onDisappear { job?.cancel(); loading = false }
    }

    @ViewBuilder private var search: some View {
        HStack {
            TextField("Search HeyGluco", text: $query)
                .submitLabel(.search).onSubmit { find() }
            if loading { ProgressView() }
            Button("Search") { find() }.buttonStyle(.borderless)
                .disabled(loading || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.secondary) }
        ForEach(results) { item in
            Button { select(item) } label: {
                VStack(alignment: .leading) {
                    Text(item.title)
                    if !item.amount.isEmpty { Text(item.amount).font(.caption) }
                }
            }.disabled(loading)
        }
    }

    @ViewBuilder private var fields: some View {
        TextField("Product name", text: $card.name, axis: .vertical)
        TextField("Price including currency (optional)", text: $card.price)
        if card.photo != nil { Button("Remove photo") { card.photo = nil } }
        Toggle("QR code", isOn: $card.qr)
        if card.qr {
            TextField("https://heygluco.ro/…", text: $card.link)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            if ShopCard.trusted(card.link) == nil || card.link.utf8.count > 200 {
                Text("Use a short HTTPS link to heygluco.ro.").font(.caption)
            }
        }
        GeometryReader { geo in
            ShopBanner(card: card, number: number, total: total).scaleEffect(min(1, geo.size.width / 390), anchor: .topLeading)
        }.frame(height: 134)
        Text("Check the name, price and QR destination before export. Clear the price to hide it.")
            .font(.footnote).foregroundStyle(.secondary)
    }

    @ViewBuilder private var timing: some View {
        if !automatic {
        Button("Start at playhead") {
            let time = playhead()
            if time.isFinite && time >= 0 && time < duration {
                card.start = time
                card.end = min(duration, time + 5)
            }
        }
        Text("Start · \(card.start, specifier: "%.1f") s")
        Slider(value: $card.start, in: 0...duration).accessibilityLabel("Product start")
        Text("End · \(card.end, specifier: "%.1f") s")
        Slider(value: $card.end, in: 0...duration).accessibilityLabel("Product end")
        if card.end <= card.start { Text("End must be after start.").foregroundStyle(Theme.recordRed) }
        }
        Text("Vertical position")
        Slider(value: $card.position, in: 0.03...0.97).accessibilityLabel("Product position")

    }

    private func find() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !loading, !term.isEmpty,
              var parts = URLComponents(string: "https://heygluco.ro/wp-json/wc/store/v1/products") else { return }
        parts.queryItems = [URLQueryItem(name: "search", value: term), URLQueryItem(name: "per_page", value: "12")]
        guard let url = parts.url else { return }
        results = []
        message = ""
        loading = true
        job = Task { @MainActor in
            defer { if !Task.isCancelled { loading = false } }
            do {
                let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12))
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let items = try JSONDecoder().decode([ShopItem].self, from: data)
                guard !Task.isCancelled else { return }
                results = items
                message = items.isEmpty ? "No results. Try another term or enter details manually." : "Select a product below."
            } catch {
                if !Task.isCancelled { message = "Store unavailable. Enter details manually or retry." }
            }
        }
    }

    private func select(_ item: ShopItem) {
        results = []
        card.name = item.title
        card.price = item.amount
        card.link = item.permalink
        card.photo = nil
        message = item.amount.isEmpty ? "Add a price for the exact variant if needed." : ""
        guard let photo = item.images?.first, let url = ShopCard.trusted(photo.thumbnail ?? photo.src ?? "") else { return }
        loading = true
        job = Task { @MainActor in
            defer { if !Task.isCancelled { loading = false } }
            do {
                let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 10))
                guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 5_000_000,
                      UIImage(data: data) != nil else { throw URLError(.cannotDecodeContentData) }
                if !Task.isCancelled { card.photo = data }
            } catch {
                if !Task.isCancelled { message = "Photo unavailable. The text card still works." }
            }
        }
    }
}

struct ProductDeck: Equatable {
    enum Mode: String, CaseIterable {
        case single = "Single Product"
        case auto = "Auto Carousel"
        case manual = "Manual Timeline"
    }
    var enabled = false
    var items = [ShopCard()]
    var mode: Mode = .single
    var offset = 0.0
    var seconds = 5.0
    var scale = 1.0
    var fade = false

    var scheduled: [ShopCard] {
        switch mode {
        case .single: return Array(items.prefix(1))
        case .manual: return items.sorted { $0.start < $1.start }
        case .auto:
            return items.enumerated().map { index, item in
                var copy = item
                copy.start = offset + Double(index) * seconds
                copy.end = offset + Double(index + 1) * seconds
                return copy
            }
        }
    }

    func problem(_ duration: Double) -> String? {
        guard !items.isEmpty && items.count <= 5 else { return "Choose one to five products." }
        let list = scheduled
        if mode == .auto, let last = list.last, last.end > duration {
            return String(format: "Carousel ends at %.1f s. Start earlier or shorten the intervals.", last.end)
        }
        var edge = 0.0
        for item in list {
            let number = (items.firstIndex { $0.id == item.id } ?? 0) + 1
            if !item.valid(duration) { return "Check product \(number) — name, timing and QR link." }
            if item.start < edge { return "Product \(number) overlaps an earlier card. Adjust its timing." }
            edge = item.end
        }
        return nil
    }

    func valid(_ duration: Double) -> Bool { problem(duration) == nil }
}

private struct DeckPanel: View {
    @Binding var deck: ProductDeck
    @Binding var loading: Bool
    let duration: Double
    let playhead: () -> Double
    let preview: () -> Void
    @State private var selected = 0

    private var index: Int { deck.mode == .single ? 0 : min(selected, deck.items.count - 1) }

    var body: some View {
        Section("Product Overlay") {
            Toggle("Show products", isOn: $deck.enabled)
                .onChange(of: deck.enabled) { _, on in
                    if on && deck.items[0].end == 0 { deck.items[0].end = min(5, duration) }
                }.disabled(loading)
            if deck.enabled {
                options.disabled(loading)
                if deck.mode != .single { selection.disabled(loading) }
            }
        }
        if deck.enabled {
            let item = deck.items[index]
            let list = deck.scheduled
            let row = list.firstIndex { $0.id == item.id } ?? 0
            Section("Product \(index + 1)") {
                ShopPanel(card: binding(for: item), loading: $loading, duration: duration,
                          playhead: playhead, automatic: deck.mode == .auto, number: row, total: list.count)
                    .id(item.id)
            }
            Section("Playback order") {
                ForEach(list, id: \.id) { entry in
                    HStack {
                        Text(entry.name.isEmpty ? "Untitled product" : entry.name).lineLimit(1)
                        Spacer()
                        Text(String(format: "%.1f – %.1f s", entry.start, entry.end))
                            .font(.footnote.monospacedDigit())
                    }
                }
                if let issue = deck.problem(duration) {
                    Text(issue).font(.footnote).foregroundStyle(Theme.recordRed)
                }
                Button("Preview products", action: preview).disabled(loading || !deck.valid(duration))
            }
        }
    }

    private func binding(for item: ShopCard) -> Binding<ShopCard> {
        Binding(get: { deck.items.first { $0.id == item.id } ?? item }, set: { value in
            if let i = deck.items.firstIndex(where: { $0.id == item.id }) { deck.items[i] = value }
        })
    }

    @ViewBuilder private var options: some View {
        Picker("Mode", selection: $deck.mode) {
            ForEach(ProductDeck.Mode.allCases, id: \.rawValue) { Text($0.rawValue).tag($0) }
        }.onChange(of: deck.mode) { old, new in
            selected = 0
            if old == .auto && new == .manual {
                var copy = deck
                copy.mode = .auto
                if let last = copy.scheduled.last, last.end <= duration { deck.items = copy.scheduled }
            }
        }
        if deck.mode == .single && deck.items.count > 1 {
            Text("Only the first product will be exported. Switch back to see all products.").font(.footnote)
        }
        if deck.mode == .auto {
            Stepper("Per product · \(Int(deck.seconds)) s", value: $deck.seconds, in: 3...10, step: 1)
            Text("Start · \(deck.offset, specifier: "%.1f") s")
            Slider(value: $deck.offset, in: 0...duration).accessibilityLabel("Carousel start")
            Button("Start carousel at playhead") {
                let t = playhead()
                if t.isFinite { deck.offset = min(duration, max(0,t)) }
            }
        }
        Picker("Transition", selection: $deck.fade) {
            Text("Slide").tag(false)
            Text("Fade").tag(true)
        }.pickerStyle(.segmented)
        Text("Card size · \(Int((deck.scale * 100).rounded()))%")
        Slider(value: $deck.scale, in: 0.6...1, step: 0.05).accessibilityLabel("Card size")
    }

    @ViewBuilder private var selection: some View {
        Picker("Edit product", selection: $selected) {
            ForEach(deck.items.indices, id: \.self) { i in Text("\(i + 1)").tag(i) }
        }.pickerStyle(.segmented)
        HStack {
            Button("Add product") {
                var next = ShopCard()
                let edge = deck.items.map(\.end).max() ?? 0
                next.start = min(duration, edge)
                next.end = min(duration, edge + 5)
                next.position = deck.items[index].position
                deck.items.append(next)
                selected = deck.items.count - 1
            }.disabled(deck.items.count >= 5)
            Spacer()
            Button("Remove", role: .destructive) {
                let i = index
                selected = max(0, i - 1)
                deck.items.remove(at: i)
            }.disabled(deck.items.count <= 1)
        }.buttonStyle(.borderless)
        if deck.mode == .auto && deck.items.count > 1 {
            HStack {
                Button("Move earlier") { move(-1) }.disabled(index == 0)
                Spacer()
                Button("Move later") { move(1) }.disabled(index + 1 >= deck.items.count)
            }.buttonStyle(.borderless)
        }
    }

    private func move(_ step: Int) {
        let target = index + step
        guard deck.items.indices.contains(target) else { return }
        let source = index
        deck.items.swapAt(source, target)
        selected = target
    }
}

enum StudioGuide: String, CaseIterable {
    case off = "Off", reels = "Instagram Reels", tiktok = "TikTok", shorts = "YouTube Shorts"

    // Editorial margins, not platform guarantees.
    var margins: (top: CGFloat, right: CGFloat, bottom: CGFloat) {
        switch self {
        case .off: return (0, 0, 0)
        case .reels: return (0.14, 0.16, 0.26)
        case .tiktok: return (0.12, 0.19, 0.24)
        case .shorts: return (0.10, 0.18, 0.22)
        }
    }
}

struct StudioGuidePicker: View {
    @Binding var guide: StudioGuide
    var body: some View {
        Picker("Safe area", selection: $guide) {
            ForEach(StudioGuide.allCases, id: \.rawValue) { Text($0.rawValue).tag($0) }
        }
    }
}

struct StudioGuideView: View {
    let guide: StudioGuide
    var body: some View {
        Canvas { context, size in
            guard guide != .off else { return }
            let m = guide.margins
            let safe = CGRect(x: size.width * 0.07, y: size.height * m.top,
                              width: size.width * (0.93 - m.right),
                              height: size.height * (1 - m.top - m.bottom))
            var shade = Path(CGRect(origin: .zero, size: size))
            shade.addRect(safe)
            context.fill(shade, with: .color(.black.opacity(0.27)), style: FillStyle(eoFill: true))
            context.stroke(Path(safe), with: .color(.white.opacity(0.88)),
                           style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct StudioDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let bytes: Data
    let name: String
    let kind: UTType
    init(_ bytes: Data, name: String, kind: UTType) {
        self.bytes = bytes
        self.name = name
        self.kind = kind
    }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.init(data, name: "HeyGluco", kind: .data)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

private extension CaptionEditor {
    var studioControls: some View {
        Section {
            Picker("Video format", selection: $format) {
                ForEach(StudioFormat.allCases, id: \.rawValue) { Text($0.rawValue).tag($0) }
            }
            if format != .original {
                Picker("Framing", selection: $fill) {
                    Text("Fit + blur").tag(false)
                    Text("Center crop").tag(true)
                }.pickerStyle(.segmented)
                if fill { Text("Check the edges for cropped faces, Gluco or screen content.").font(.footnote) }
            }
            StudioGuidePicker(guide: $guide)
            Button("Preview at playhead", systemImage: "play.rectangle") {
                preview(from: playheadTime, play: false)
            }.disabled(!valid)
            Button("Save cover · JPEG", systemImage: "photo") { makeCover() }.disabled(!valid)
            Button("Export captions · SRT", systemImage: "captions.bubble") {
                player.pause()
                outputFile = StudioDocument(Data(StudioSRT.encode(silence.captions(cues)).utf8),
                    name: "HeyGluco.srt", kind: UTType(filenameExtension: "srt") ?? .data)
                showingFile = true
            }.disabled(!CaptionCue.valid(cues, duration: duration) || silence.captions(cues).count != cues.count)
        } header: {
            Text("Social Media Studio")
        } footer: {
            Text("Tap Preview after changes. Pause on a frame to save it with your edits. Dashed guides are approximate and never exported.")
        }
    }

    var playheadTime: Double {
        let t = player.currentTime().seconds
        return t.isFinite ? min(max(0, playingEdit.source(t)), max(0, duration - 0.01)) : 0
    }

    func makeCover() {
        guard !busy && valid else { return }
        player.pause()
        let time = CMTime(seconds: silence.output(playheadTime), preferredTimescale: 60000)
        progress = "Preparing cover…"
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let asset = try silence.asset(clip.url, duration: duration)
                let generator = AVAssetImageGenerator(asset: asset)
                generator.videoComposition = try composition(asset)
                generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 15)
                generator.requestedTimeToleranceAfter = .zero
                // Keep the generator and its mutable composition on the main actor.
                // Only the completed frame crosses the callback boundary.
                defer { withExtendedLifetime(generator) {} }
                let frame: CGImage = try await withCheckedThrowingContinuation { continuation in
                    generator.generateCGImageAsynchronously(for: time) { image, _, failure in
                        if let image {
                            continuation.resume(returning: image)
                        } else if let failure {
                            continuation.resume(throwing: failure)
                        } else {
                            continuation.resume(throwing: CaptionProblem("No frame available for this cover."))
                        }
                    }
                }
                try Task.checkCancellation()
                guard let data = UIImage(cgImage: frame).jpegData(compressionQuality: 0.96)
                else { throw CaptionProblem("Cannot create the cover.") }
                outputFile = StudioDocument(data, name: "HeyGluco-cover.jpg", kind: .jpeg)
                showingFile = true
            } catch {
                status = Task.isCancelled ? "Cover cancelled." : error.localizedDescription
            }
        }
    }
}

private extension CaptionEditor {
    var outdatedCuts: Bool {
        guard smart, !silence.cuts.isEmpty else { return false }
        return quiet == nil || proposals.filter { !keep.contains($0.id) } != silence.cuts
    }

    var pauseLimit: Double { mode == .custom ? minimum : mode.minimum }

    var proposals: [QuietSpan] {
        let guardTime: Double
        switch mode {
        case .natural: guardTime = 0.30
        case .balanced: guardTime = 0.18
        case .dynamic: guardTime = 0.12
        case .custom: guardTime = padding
        }
        let speech = cues.filter { $0.start.isFinite && $0.end > $0.start }.map {
            QuietSpan(start: $0.start, end: $0.end)
        }
        return SilenceEdit.proposals(quiet ?? [], minimum: pauseLimit, padding: guardTime,
                                     protected: clip.protected + speech)
    }

    var silenceControls: some View {
        Section {
            Picker("Pace", selection: $mode) {
                ForEach(SilenceMode.allCases, id: \.rawValue) { Text($0.rawValue).tag($0) }
            }
            .onChange(of: mode) { _, _ in
                keep.removeAll()
                if threshold != -42 { quiet = nil; threshold = -42 }
            }
            if mode == .custom {
                Stepper("Minimum · \(minimum, specifier: "%.1f") s", value: $minimum, in: 0.5...6, step: 0.1)
                Stepper("Keep each side · \(padding, specifier: "%.2f") s", value: $padding, in: 0.10...0.45, step: 0.05)
                    .onChange(of: padding) { _, _ in keep.removeAll() }
                Stepper("Quiet below \(Int(threshold)) dBFS", value: $threshold, in: -60 ... -30, step: 2)
                    .onChange(of: threshold) { _, _ in quiet = nil; keep.removeAll() }
            }
            Button(quiet == nil ? "Analyze pauses" : "Analyze again", systemImage: "waveform") { analyzePauses() }
            if quiet != nil { pauseReview }
            if !silence.cuts.isEmpty {
                if outdatedCuts {
                    Text("Cuts changed. Reapply your selection or restore original timing before export.")
                        .font(.footnote).foregroundStyle(Theme.recordRed)
                }
                Text(String(format: "Applied · %.1f s removed", silence.removed)).foregroundStyle(Theme.teal)
                Button("Restore original timing") {
                    let t = playheadTime
                    silence = SilenceEdit()
                    preview(from: t, play: false)
                }
            }
        } header: {
            Text("Smart Silence Removal")
        } footer: {
            Text("Quiet intervals of at least \(pauseLimit, specifier: "%.1f") s are reviewed locally. Screen clips, transitions and existing captions are protected. Times below refer to the original. Only applied cuts affect export.")
        }
    }

    @ViewBuilder var pauseReview: some View {
        let candidates = proposals
        let plan = SilenceEdit(cuts: candidates.filter { !keep.contains($0.id) })
        if candidates.isEmpty {
            Text("No eligible pauses at this setting.").font(.footnote)
        } else {
            LabeledContent("Original", value: String(format: "%.1f s", duration))
            LabeledContent("Proposed", value: String(format: "%.1f s", duration - plan.removed))
            LabeledContent("Time saved", value: String(format: "%.1f s", plan.removed))
            DisclosureGroup("Review pauses · \(plan.cuts.count) of \(candidates.count)") {
                ForEach(candidates) { gap in
                    VStack(alignment: .leading) {
                        Toggle(isOn: Binding(get: { !keep.contains(gap.id) }, set: { remove in
                            if remove { keep.remove(gap.id) } else { keep.insert(gap.id) }
                        })) {
                            Text(String(format: "Trim %.2f – %.2f s", gap.start, gap.end))
                                .font(.subheadline.monospacedDigit())
                        }
                        Button("Listen to original", systemImage: "play.circle") {
                            player.pause()
                            playingEdit = SilenceEdit()
                            player.replaceCurrentItem(with: AVPlayerItem(url: clip.url))
                            aspect = originalAspect
                            player.seek(to: CMTime(seconds: max(0, gap.start - 1), preferredTimescale: 600),
                                        toleranceBefore: .zero, toleranceAfter: .zero)
                            player.play()
                        }.buttonStyle(.borderless)
                    }
                }
            }
            if plan != silence {
                Text("Pending changes. Apply to update the export.").font(.footnote)
            }
            Button("Apply & preview", systemImage: "scissors") {
                silence = plan
                preview(from: max(0, (plan.cuts.first?.start ?? 0) - 1.5))
            }.disabled(!valid || (plan.cuts.isEmpty && silence.cuts.isEmpty))
        }
    }

    func analyzePauses() {
        guard !busy else { return }
        player.pause()
        progress = "Analyzing microphone audio…"
        let url = clip.url
        let length = duration
        let db = threshold
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let scan = Task.detached(priority: .userInitiated) {
                    try await QuietAudio.scan(url, duration: length, db: db)
                }
                let result = try await withTaskCancellationHandler(operation: {
                    try await scan.value
                }, onCancel: { scan.cancel() })
                try Task.checkCancellation()
                quiet = result
                keep.removeAll()
                status = "Review the proposed cuts before applying. Your original is unchanged."
            } catch {
                status = Task.isCancelled ? "Analysis cancelled." : error.localizedDescription
            }
        }
    }
}
