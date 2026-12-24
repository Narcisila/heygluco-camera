import SwiftUI

/// Everything the user can configure.
///
/// Uses a plain grouped `List` rather than a bespoke design: settings are the
/// one place in a camera app where familiarity beats personality, and the system
/// controls bring accessibility, Dynamic Type and keyboard navigation for free.
struct SettingsScreen: View {

    /// What the capture session actually negotiated with the hardware.
    ///
    /// Shown because on a MultiCam session the answer is genuinely
    /// device-dependent — asking for 4K does not mean getting it — and "what did
    /// my phone actually give me" is a fair question for the user to be able to
    /// answer. `nil` before the session has started.
    var negotiated: NegotiatedConfiguration?

    @Environment(SettingsStore.self) private var settingsStore
    @Environment(DeviceConditionMonitor.self) private var conditions
    @Environment(\.dismiss) private var dismiss

    @State private var isConfirmingReset = false

    var body: some View {
        @Bindable var store = settingsStore

        NavigationStack {
            List {
                videoSection(store: $store)
                layoutSection(store: $store)
                cameraSection(store: $store)
                Section {
                    HStack(spacing: 12) {
                        Image("HeyMark").resizable().scaledToFit().frame(width: 38, height: 38)
                            .accessibilityHidden(true)
                        Text("HeyGluco Camera").font(.headline).foregroundStyle(Theme.cream)
                        Spacer()
                        GlucoBadge(animated: store.settings.showsGluco && store.settings.animatesGluco).frame(height: 58)
                            .accessibilityHidden(true)
                    }
                    Toggle("Gluco on video", isOn: $store.settings.showsGluco)
                        .accessibilityIdentifier("settings.gluco")
                    if store.settings.showsGluco {
                        Picker("Gluco style", selection: $store.settings.animatesGluco) {
                            Text("Static").tag(false)
                            Text("Wave").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("settings.glucoStyle")
                        GlucoControls(placement: $store.settings.glucoPlacement, animated: store.settings.animatesGluco)
                    }
                } footer: {
                    Text("Drag Gluco on the camera preview before recording. The same placement applies to screen recordings. Original camera streams stay clean.")
                }
                Section {
                    Toggle("Auto Captions", isOn: $store.settings.autoCaptions)
                        .accessibilityIdentifier("settings.autoCaptions")
                } header: {
                    Text("Romanian captions")
                } footer: {
                    Text("Open Edit Captions after saving the original. Recognition runs on device when supported. Apple processing requires a separate choice. Export saves a second video.")
                }
                recordingSection(store: $store)
                if #available(iOS 27.0, *) {
                    ScreenTransitionSettings(first: $store.settings.entryCoverSeconds,
                                             last: $store.settings.returnCoverSeconds)
                }
                behaviourSection(store: $store)
                if let negotiated {
                    captureStatusSection(negotiated)
                }
                aboutSection
            }
            .tint(Theme.teal)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("settings.done")
                }
            }
            .confirmationDialog(
                "Reset all settings?",
                isPresented: $isConfirmingReset,
                titleVisibility: .visible
            ) {
                Button("Reset", role: .destructive) { settingsStore.resetToDefaults() }
                Button("Cancel", role: .cancel) {}
            }
        }
        // Deliberately *not* marked as an accessibility container: doing so
        // flattens the list's rows, and the individual toggles and pickers stop
        // being addressable by VoiceOver or by the UI tests.
        .accessibilityIdentifier("settingsScreen")
    }

    // MARK: - Sections

    private func videoSection(store: Bindable<SettingsStore>) -> some View {
        Section {
            Picker("Resolution", selection: store.settings.quality) {
                ForEach(VideoQuality.allCases) { quality in
                    Text(quality.displayName).tag(quality)
                }
            }
            .accessibilityIdentifier("settings.quality")

            Picker("Frame Rate", selection: store.settings.frameRate) {
                ForEach(CaptureFrameRate.allCases) { rate in
                    Text(rate.displayName).tag(rate)
                }
            }
            .accessibilityIdentifier("settings.frameRate")

            Picker("Codec", selection: store.settings.codec) {
                ForEach(VideoCodecPreference.allCases) { codec in
                    Text(codec.displayName).tag(codec)
                }
            }
            .accessibilityIdentifier("settings.codec")
        } header: {
            Text("Video")
        } footer: {
            Text(
                "Running two cameras at once has a hardware budget. If the settings above don’t fit, HeyGluco Camera quietly steps down — the smaller window first, then the frame rate — and tells you what it settled on."
            )
        }
    }

    private func layoutSection(store: Bindable<SettingsStore>) -> some View {
        Section {
            Picker("Default Layout", selection: store.settings.defaultLayout) {
                ForEach(VideoLayout.allCases) { layout in
                    Label(layout.displayName, systemImage: layout.symbolName).tag(layout)
                }
            }
            .accessibilityIdentifier("settings.defaultLayout")

            Picker("Default Camera", selection: store.settings.defaultDominantCamera) {
                ForEach(CameraSource.allCases) { source in
                    Text(source.displayName).tag(source)
                }
            }
            .accessibilityIdentifier("settings.defaultCamera")
        } header: {
            Text("Layout")
        } footer: {
            Text("Solo shows one camera. Tap the camera swap button to switch while recording. Default Camera applies to Solo at launch.")
        }
    }

    private func cameraSection(store: Bindable<SettingsStore>) -> some View {
        Section {
            Picker("Preferred Rear Lens", selection: store.settings.preferredRearLens) {
                ForEach(CameraLens.allCases) { lens in
                    Text(lens.displayName).tag(lens)
                }
            }
            .accessibilityIdentifier("settings.rearLens")

            Toggle("Mirror Front Camera", isOn: store.settings.mirrorFrontCamera)
                .accessibilityIdentifier("settings.mirror")
        } header: {
            Text("Camera")
        } footer: {
            Text(
                "Mirroring applies to the preview and the recording together, so what you record always matches what you saw. Not every lens can be paired with the front camera — unavailable ones are hidden."
            )
        }
    }

    private func recordingSection(store: Bindable<SettingsStore>) -> some View {
        Section {
            Toggle("Save Original Streams", isOn: store.settings.saveIndividualStreams)
                .accessibilityIdentifier("settings.saveStreams")
        } header: {
            Text("Recording")
        } footer: {
            Text(
                "Also saves each camera’s untouched video alongside the combined one — three files per take instead of one, and roughly three times the storage."
            )
        }
    }

    private func behaviourSection(store: Bindable<SettingsStore>) -> some View {
        Section {
            Toggle("Keep Screen Awake While Recording", isOn: store.settings.keepScreenAwakeWhileRecording)
                .accessibilityIdentifier("settings.keepAwake")

            Toggle("Haptic Feedback", isOn: store.settings.hapticsEnabled)
                .accessibilityIdentifier("settings.haptics")
        } header: {
            Text("Behaviour")
        }
    }

    /// What the hardware granted, as opposed to what was asked for.
    private func captureStatusSection(_ negotiated: NegotiatedConfiguration) -> some View {
        Section {
            LabeledContent("Capturing At") {
                Text("\(negotiated.quality.displayName) · \(negotiated.frameRate) fps")
                    .foregroundStyle(negotiated.wasDowngraded ? .orange : .secondary)
            }
            .accessibilityIdentifier("diagnostics.capturing")

            LabeledContent("Front Camera", value: Self.dimensions(negotiated.frontDimensions))
            LabeledContent("Rear Camera", value: Self.dimensions(negotiated.rearDimensions))
            LabeledContent("Recording Size", value: Self.dimensions(negotiated.mergedDimensions))

            // The number the whole negotiation exists to keep at or below 1.00.
            LabeledContent("Hardware Cost") {
                Text(String(format: "%.2f", negotiated.hardwareCost))
                    .monospacedDigit()
                    .foregroundStyle(negotiated.hardwareCost > 0.9 ? .orange : .secondary)
            }
            .accessibilityIdentifier("diagnostics.hardwareCost")

            LabeledContent("System Pressure") {
                Text(String(format: "%.2f", negotiated.systemPressureCost))
                    .monospacedDigit()
            }
        } header: {
            Text("Capture Status")
        } footer: {
            if negotiated.wasDowngraded {
                Text(
                    "You asked for \(negotiated.requestedQuality.displayName). Running both cameras at that setting exceeded this device’s hardware budget, so HeyGluco Camera stepped down to \(negotiated.quality.displayName)."
                )
            } else {
                Text(
                    "Hardware cost is how much of the device's simultaneous-capture budget the current settings use. It must stay at or below 1.00 — HeyGluco Camera reduces quality automatically to keep it there."
                )
            }
        }
    }

    private static func dimensions(_ size: CGSize) -> String {
        guard size.width > 0, size.height > 0 else { return "—" }
        return "\(Int(size.width)) × \(Int(size.height))"
    }

    private var aboutSection: some View {
        Section {
            LabeledContent("Version", value: Self.versionString)

            LabeledContent("Thermal State", value: thermalDescription)
                .accessibilityIdentifier("settings.thermal")

            Button("Reset All Settings", role: .destructive) {
                isConfirmingReset = true
            }
            .accessibilityIdentifier("settings.reset")
        } header: {
            Text("About")
        } footer: {
            Text("HeyGluco Camera processes video on your device.")
        }
    }

    private var thermalDescription: String {
        switch conditions.thermalState {
        case .nominal: String(localized: "Normal", comment: "Thermal state")
        case .fair: String(localized: "Warm", comment: "Thermal state")
        case .serious: String(localized: "Hot", comment: "Thermal state")
        case .critical: String(localized: "Critical", comment: "Thermal state")
        }
    }

    private static var versionString: String {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }
}

#Preview {
    SettingsScreen(negotiated: .unknown)
        .environment(SettingsStore(defaults: UserDefaults(suiteName: "preview") ?? .standard))
        .environment(DeviceConditionMonitor())
}

private struct GlucoControls: View {
    @Binding var placement: GlucoPlacement
    let animated: Bool

    var body: some View {
        VStack(spacing: 16) {
            GeometryReader { proxy in
                let box = placement.rect(in: proxy.size, animated: animated)
                ZStack {
                    LinearGradient(colors: [Theme.cream, Theme.teal.opacity(0.35)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    GlucoBadge(animated: animated)
                        .frame(width: box.width, height: box.height)
                        .opacity(placement.opacity)
                        .position(x: box.midX, y: box.midY)
                }
            }
            .frame(height: 154)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .accessibilityHidden(true)
            VStack(spacing: 4) {
                LabeledContent("Size", value: "\(Int((placement.width * 100).rounded()))%")
                Slider(value: $placement.width, in: 0.08...0.30, step: 0.01)
                    .accessibilityLabel("Gluco size")
                    .accessibilityValue("\(Int((placement.width * 100).rounded())) percent")
                    .accessibilityIdentifier("settings.glucoSize")
            }
            VStack(spacing: 4) {
                LabeledContent("Opacity", value: "\(Int((placement.opacity * 100).rounded()))%")
                Slider(value: $placement.opacity, in: 0.10...1, step: 0.05)
                    .accessibilityLabel("Gluco opacity")
                    .accessibilityValue("\(Int((placement.opacity * 100).rounded())) percent")
                    .accessibilityIdentifier("settings.glucoOpacity")
            }
            Button("Reset size, opacity and position") { placement = GlucoPlacement() }
                .buttonStyle(.borderless)
                .font(.subheadline)
                .accessibilityIdentifier("settings.resetGluco")
        }
        .padding(.vertical, 6)
    }
}

private struct ScreenTransitionSettings: View {
    @Binding var first: Double
    @Binding var last: Double

    var body: some View {
        Section {
            Stepper(value: $first, in: 0...4, step: 0.1) {
                LabeledContent("Camera to screen", value: first < 0.05 ? "Off" : String(format: "%.1f s", first))
            }
            .accessibilityIdentifier("settings.entryCover")
            Stepper(value: $last, in: 0...4, step: 0.1) {
                LabeledContent("Screen to camera", value: last < 0.05 ? "Off" : String(format: "%.1f s", last))
            }
            .accessibilityIdentifier("settings.returnCover")
        } header: {
            Text("Screen transitions")
        } footer: {
            Text("Cover the first and last seconds of your screen clip. Short clips use shorter transitions. Set either duration to zero to turn it off.")
        }
    }
}
