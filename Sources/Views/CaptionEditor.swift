import SwiftUI
import AVKit
import CoreImage
@preconcurrency import Speech

@MainActor
struct CaptionEditor: View {
    let clip: CaptionClip
    let close: () -> Void
    @AppStorage("product.editor") private var productEditor = false
    @State private var shopLoading = false
    @State private var card = ShopCard()
    @State private var savedCard = ShopCard()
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
        return cues.isEmpty ? card.enabled : CaptionCue.valid(cues, duration: duration)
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
            .navigationTitle("Edit Captions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        if (cues.isEmpty || exported == cues) && savedCard == card { close() } else { confirmClose = true }
                    }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Export Video") { export() }.disabled(busy || !valid)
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
        .task {
            do {
                let asset = AVURLAsset(url: clip.url)
                let length = try await asset.load(.duration)
                guard length.isNumeric, length.seconds > 0 else { throw CaptionProblem("Invalid clip duration.") }
                duration = length.seconds
                player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
                status = "Original saved in Photos. Review names, numbers and units before export."
                if !clip.transcribe { status = "Original saved. Add a product below and preview before export." }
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
                if productEditor && duration > 0 {
                    ShopPanel(card: $card, loading: $shopLoading, duration: duration, playhead: { player.currentTime().seconds }) {
                        preview(from: card.start)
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
                    if !cues.isEmpty && !valid {
                        Text("Check empty captions, text over 64 characters, overlapping times and clip limits.")
                            .font(.footnote).foregroundStyle(Theme.recordRed)
                    }
                    ForEach($cues) { $cue in
                        CaptionRow(cue: $cue, duration: duration) {
                            if valid { preview(from: cue.start) }
                            else { player.seek(to: CMTime(seconds: cue.start, preferredTimescale: 600)) }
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
        let current = player.currentTime().seconds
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
        let asset = AVURLAsset(url: clip.url)
        let item = AVPlayerItem(asset: asset)
        do { item.videoComposition = try composition(asset) }
        catch { status = error.localizedDescription; return }
        player.replaceCurrentItem(with: item)
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        if play { player.play() }
    }

    private func composition(_ asset: AVAsset) throws -> AVVideoComposition {
        var product: ProductLayer?
        if card.enabled {
            guard card.valid(duration) else { throw CaptionProblem("Check product details and timing.") }
            let renderer = ImageRenderer(content: ShopBanner(card: card))
            renderer.scale = 3
            guard let image = renderer.cgImage else { throw CaptionProblem("Cannot render the product card.") }
            product = ProductLayer(bitmap: image, start: card.start, end: card.end, position: card.position)
        }
        return CaptionPainter(cues, style: style, position: position, product: product).composition(for: asset)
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
                let asset = AVURLAsset(url: clip.url)
                guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality)
                else { throw CaptionProblem("Cannot open the video exporter.") }
                session.videoComposition = try composition(asset)
                try await session.export(to: output, as: .mov)
                try Task.checkCancellation()
                let result = AVURLAsset(url: output)
                let length = try await result.load(.duration)
                let videos = try await result.loadTracks(withMediaType: .video)
                let originalSound = try await asset.loadTracks(withMediaType: .audio)
                let sounds = try await result.loadTracks(withMediaType: .audio)
                guard abs(length.seconds - duration) < 0.25, !videos.isEmpty,
                      originalSound.isEmpty || !sounds.isEmpty else { throw CaptionProblem("The exported file is incomplete.") }
                try Task.checkCancellation()
                saving = true
                try await PhotoLibraryService().save(videoAt: output)
                exported = cues
                savedCard = card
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

private struct ShopCard: Equatable {
    var enabled = false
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
        .frame(width: 390, height: 122)
        .background(Theme.cream, in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct ShopPanel: View {
    @Binding var card: ShopCard
    @Binding var loading: Bool
    let duration: Double
    let playhead: () -> Double
    let preview: () -> Void
    @State private var query = ""
    @State private var results: [ShopItem] = []
    @State private var message = ""
    @State private var job: Task<Void, Never>?

    var body: some View {
        Section("Product Overlay") {
            Toggle("Show product", isOn: $card.enabled)
                .onChange(of: card.enabled) { _, enabled in
                    if enabled && card.end == 0 { card.end = min(duration, 5) }
                }
            if card.enabled {
                search
                fields
                timing
            }
        }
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
            ShopBanner(card: card).scaleEffect(min(1, geo.size.width / 390), anchor: .topLeading)
        }.frame(height: 122)
        Text("Check the name, price and QR destination before export. Clear the price to hide it.")
            .font(.footnote).foregroundStyle(.secondary)
    }

    @ViewBuilder private var timing: some View {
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
        Text("Vertical position")
        Slider(value: $card.position, in: 0.03...0.97).accessibilityLabel("Product position")
        Button("Preview product") { preview() }.disabled(!card.valid(duration) || loading)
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
