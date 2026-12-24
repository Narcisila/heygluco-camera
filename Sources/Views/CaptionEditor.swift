import SwiftUI
import AVKit
@preconcurrency import Speech

@MainActor
struct CaptionEditor: View {
    let clip: CaptionClip
    let close: () -> Void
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

    private var valid: Bool { CaptionCue.valid(cues, duration: duration) }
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
                        if cues.isEmpty || exported == cues { close() } else { confirmClose = true }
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
                if !local {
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
                    Text("Swipe left to delete. Tap a timestamp to play. Times are in seconds. Export saves another copy with permanent captions.")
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
                let output = try await RomanianCaptions.transcribe(clip.url, duration: duration, local: localOnly, hints: hints) { i, total in
                    progress = "Transcribing \(i) / \(total)…"
                }
                try Task.checkCancellation()
                cues = output
                status = "Check names, numbers and units. The original is in Photos."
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
        item.videoComposition = CaptionPainter(cues, style: style, position: position).composition(for: asset)
        player.replaceCurrentItem(with: item)
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        if play { player.play() }
    }

    private func export() {
        guard valid, !busy else { return }
        player.pause()
        dismissKeyboard()
        progress = "Exporting captions…"
        work = Task { @MainActor in
            let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
            defer { try? FileManager.default.removeItem(at: output); saving = false; work = nil }
            do {
                let asset = AVURLAsset(url: clip.url)
                guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality)
                else { throw CaptionProblem("Cannot open the video exporter.") }
                session.videoComposition = CaptionPainter(cues, style: style, position: position).composition(for: asset)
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
                status = "Captioned copy saved in Photos. Your original is unchanged."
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
