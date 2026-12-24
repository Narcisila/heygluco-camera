import AVFoundation
import SwiftUI

/// The capture screen: two live previews, the recording HUD, and the controls.
///
/// The preview is letterboxed to the *recording* aspect ratio rather than
/// filling the phone's taller screen. That is a deliberate trade — a little
/// black at the edges in exchange for the guarantee that the file is framed
/// exactly like the preview, and for a file shaped 16:9 rather than 19.5:9.
/// The band it frees up is where the controls live, which is also how the system
/// camera lays out video mode.
struct CameraScreen: View {

    @Environment(AppEnvironment.self) private var appEnvironment
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(DeviceConditionMonitor.self) private var conditions
    @Environment(\.scenePhase) private var scenePhase

    @State private var orientation = InterfaceOrientationTracker()
    @State private var model: CameraViewModel?
    @State private var isShowingSettings = false

    @AppStorage("social.editor") private var social = false
    @AppStorage("social.guide") private var guide = StudioGuide.reels
    @State private var reader = PromptPlayback()
    @AppStorage("prompt.enabled") private var promptEnabled = false

    @State private var initialStartup = true

    private var waitingForFirstSession: Bool {
        guard let model else { return true }
        return model.status.phase == .idle || model.status.phase == .configuring
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let model {
                content(for: model)
                    .disabled(model.screenStep != .camera)
                    .fullScreenCover(item: Binding(get: { model.captionClip }, set: { _ in })) { clip in
                        CaptionEditor(clip: clip) { model.closeCaptions(clip) }
                    }
                if model.screenStep != .camera {
                    screenPanel(model)
                }
            }

            // Match the native launch screen while capture initializes.
            // Never cover subsequent session changes or screen recording.
            if initialStartup && waitingForFirstSession && !LaunchArgument.isUITesting {
                ZStack {
                    Theme.cream
                    Image("LaunchGluco").resizable().scaledToFit()
                        .frame(maxWidth: 216, maxHeight: 250)
                }
                .ignoresSafeArea()
                .accessibilityHidden(true)
            }
        }
        .onChange(of: waitingForFirstSession, initial: true) { _, waiting in
            if !waiting { initialStartup = false }
        }
        .task {
            if model == nil {
                model = CameraViewModel(appEnvironment: appEnvironment, orientation: orientation)
            }
            model?.startIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            model?.willReturn()
        }
        .onChange(of: scenePhase) { _, phase in
            // Only `.background` tears the session down. `.inactive` fires for
            // Control Centre, the app switcher and notification banners — all
            // moments the user expects to come straight back to a live preview,
            // not to a black frame that has to restart.
            switch phase {
            case .active: model?.handleForegrounding()
            case .background: model?.handleBackgrounding()
            case .inactive: break
            @unknown default: break
            }
        }
        .onChange(of: orientation.videoRotationAngle) { _, _ in
            model?.handleOrientationChange()
        }
        .onChange(of: settingsStore.settings) { _, _ in
            model?.applyLatestSettings()
        }
        .sheet(isPresented: $isShowingSettings) {
            SettingsScreen(negotiated: model?.status.negotiated)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cameraScreen")
    }

    private func screenPanel(_ model: CameraViewModel) -> some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 16) {
                if model.screenStep == .ready {
                    Image(systemName: "arrow.up.circle.fill").font(.largeTitle).foregroundStyle(Theme.teal)
                } else {
                    ProgressView().tint(Theme.teal)
                }
                Text(model.screenStep.message).font(.headline).multilineTextAlignment(.center)
                if model.screenStep == .ready {
                    Text("The entire screen, including notifications, can be recorded.")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Back to camera") { model.endScreen() }.buttonStyle(.bordered)
                }
            }.foregroundStyle(.white).padding(24)
        }
    }

    private func screenButton(_ model: CameraViewModel) -> some View {
        Button { model.chooseScreen() } label: {
            VStack(spacing: 2) {
                Image(systemName: "iphone").font(.system(size: 18, weight: .semibold))
                Text("Screen").font(.system(size: 11, weight: .bold))
            }
            .frame(width: 56, height: 44)
            .foregroundStyle(Color.black)
            .background(Theme.teal, in: Capsule())
        }
        .accessibilityLabel("Record screen")
        .accessibilityIdentifier("screenButton")
    }

    // MARK: - Layout

    @ViewBuilder
    private func content(for model: CameraViewModel) -> some View {
        switch model.status.phase {
        case .unsupported:
            UnsupportedDeviceView()
        case .failed(let error):
            CaptureFailureView(error: error) { model.startIfNeeded() }
        case .idle, .configuring, .running, .interrupted:
            captureLayout(for: model)
        }
    }

    @ViewBuilder
    private func captureLayout(for model: CameraViewModel) -> some View {
        if orientation.isLandscape {
            HStack(spacing: 0) {
                previewStage(for: model)
                controlColumn(for: model)
            }
            .overlay(alignment: .top) { toastLayer(for: model) }
        } else {
            VStack(spacing: 0) {
                previewStage(for: model)
                controlBar(for: model)
            }
            .overlay(alignment: .top) { toastLayer(for: model) }
        }
    }

    /// The letterboxed preview area, locked to the recording aspect ratio.
    private func previewStage(for model: CameraViewModel) -> some View {
        GeometryReader { proxy in
            let stage = stageSize(in: proxy.size, aspect: model.previewAspect)

            ZStack {
                Color.black
                composedPreview(for: model, in: stage)
                    .frame(width: stage.width, height: stage.height)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay {
                        if social && model.screenStep == .camera { StudioGuideView(guide: guide) }
                    }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .overlay(alignment: .topLeading) {
                hudOverlay(for: model, stage: stage, container: proxy.size)
            }
            .overlay(alignment: .leading) {
                exposureOverlay(for: model, stage: stage, container: proxy.size)
            }
            .overlay(alignment: .bottom) {
                lensOverlay(for: model, stage: stage, container: proxy.size)
            }
            .overlay(alignment: .top) {
                if promptEnabled && model.screenStep == .camera && model.status.phase.isRunning &&
                    model.captionClip == nil && !isShowingSettings && scenePhase == .active {
                    CameraPrompt(reader: reader, recording: model.status.recording == .recording,
                                 compact: proxy.size.height < 440)
                        .frame(maxWidth: min(460, proxy.size.width * 0.94))
                        .padding(.top, (proxy.size.height - stage.height) / 2 + 54)
                }
            }
        }
    }

    /// The lens picker, floating over the bottom of the preview.
    ///
    /// Overlaid rather than stacked below: on a tall phone the preview is
    /// already letterboxed to 16:9, and every row of chrome underneath it eats
    /// directly into how big that preview can be.
    @ViewBuilder
    private func lensOverlay(for model: CameraViewModel, stage: CGSize, container: CGSize) -> some View {
        if model.showsLensPicker {
            LensPicker(
                options: model.availableLenses,
                selection: model.status.activeLens
            ) { model.select(lens: $0) }
                .padding(.bottom, 14)
                .offset(y: -(container.height - stage.height) / 2)
        }
    }

    /// The two camera views, positioned by ``LayoutSolver``.
    ///
    /// This is the single place where a layout becomes pixels on screen, and the
    /// compositor consumes the very same solution for the recorded frame.
    private func composedPreview(for model: CameraViewModel, in stage: CGSize) -> some View {
        let aspect = stage.height > 0 ? stage.width / stage.height : 1
        let solution = LayoutSolver.solve(model.layout, containerAspect: aspect)

        return ZStack {
            ForEach(solution.placements.sorted(by: { $0.zIndex < $1.zIndex }), id: \.source) { placement in
                if placement.isPictureInPicture {
                    PiPWindow(
                        placement: placement,
                        containerSize: stage,
                        onMove: { model.movePiP(to: $0) },
                        onCycleSize: { model.cyclePiPSize() }
                    ) {
                        cameraView(for: placement.source, model: model)
                    }
                } else {
                    cameraView(for: placement.source, model: model)
                        .frame(width: placement.rect(in: stage).width,
                               height: placement.rect(in: stage).height)
                        .clipped()
                        .position(x: placement.rect(in: stage).midX,
                                  y: placement.rect(in: stage).midY)
                        .animation(Theme.transition, value: placement.frame)
                }
            }
        }
        .frame(width: stage.width, height: stage.height)
        .overlay {
            if model.layout.showsGluco {
                MovableGluco(stage: stage, animated: model.layout.animatesGluco,
                             placement: model.layout.glucoPlacement,
                             editable: model.status.recording == .idle && model.screenStep == .camera) { updated in
                    guard model.status.recording == .idle else { return }
                    settingsStore.settings.glucoPlacement = updated
                }
            }
        }
        .contentShape(Rectangle())
    }

    /// One camera's video, with tap-to-focus.
    private func cameraView(for source: CameraSource, model: CameraViewModel) -> some View {
        GeometryReader { proxy in
            ZStack {
                if model.status.phase.canShowPreview, !LaunchArgument.isUITesting {
                    CameraPreviewLayerView(previewLayer: model.previewLayers.layer(for: source))
                } else {
                    PlaceholderPreviewView(source: source)
                }

                if let indicator = model.focusIndicator, indicator.source == source {
                    FocusReticle()
                        .position(indicator.point)
                        .id(indicator.id)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                model.focus(atViewPoint: location, in: proxy.size, on: source)
            }
        }
    }

    // MARK: - Overlays

    private func hudOverlay(for model: CameraViewModel, stage: CGSize, container: CGSize) -> some View {
        RecordingHUD(
            isRecording: model.isRecording,
            duration: model.formattedDuration,
            storageSummary: model.storageSummary,
            thermalState: conditions.thermalState,
            droppedFrames: model.status.droppedFrames,
            negotiated: model.status.negotiated
        )
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .frame(width: stage.width)
        .offset(
            x: (container.width - stage.width) / 2,
            y: (container.height - stage.height) / 2
        )
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func exposureOverlay(for model: CameraViewModel, stage: CGSize, container: CGSize) -> some View {
        if model.isExposureControlVisible {
            ExposureSlider(
                value: model.status.exposureBias,
                range: model.status.exposureBiasRange,
                onChange: { model.setExposureBias($0) }
            )
            .padding(.leading, 16)
            .offset(x: (container.width - stage.width) / 2)
            .transition(.move(edge: .leading).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private func toastLayer(for model: CameraViewModel) -> some View {
        if let toast = model.toast {
            ToastBanner(message: toast) { model.dismissToast() }
                .padding(.horizontal, Theme.screenMargin)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .animation(Theme.transition, value: toast.id)
        }
    }

    // MARK: - Controls

    private func controlBar(for model: CameraViewModel) -> some View {
        VStack(spacing: 16) {
            HStack(spacing: Theme.controlSpacing) {
                if model.offersScreen {
                    screenButton(model)
                } else {
                    Image("HeyMark").resizable().scaledToFit()
                        .frame(width: 32, height: 32).accessibilityHidden(true)
                }
                utilityButtons(for: model)
            }

            HStack(spacing: 0) {
                LayoutPicker(selection: model.layout.layout) { model.select(layout: $0) }
                Spacer(minLength: 4)
                RecordButton(isRecording: model.isRecording, isEnabled: model.canToggleRecording) {
                    if !model.isRecording { reader.restart() }
                    model.toggleRecording()
                }
                Spacer(minLength: 4)
                swapButton(for: model)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity)
        .background(Color.black)
    }

    private func controlColumn(for model: CameraViewModel) -> some View {
        VStack(spacing: model.offersScreen ? 6 : 14) {
            if model.offersScreen { screenButton(model) }
            VStack(spacing: 4) {
                HStack(spacing: 6) { settingsAndTorch(for: model) }
                HStack(spacing: 6) { mirrorAndExposure(for: model) }
            }


            RecordButton(isRecording: model.isRecording, isEnabled: model.canToggleRecording) {
                if !model.isRecording { reader.restart() }
                model.toggleRecording()
            }

            HStack(spacing: 6) {
                Menu {
                    ForEach(VideoLayout.allCases) { mode in
                        Button { model.select(layout: mode) } label: {
                            Label(mode.displayName, systemImage: mode.symbolName)
                        }
                    }
                } label: {
                    Image(systemName: model.layout.layout.symbolName)
                        .frame(width: 42, height: 44)
                }
                .accessibilityLabel("Layout")
                swapButton(for: model)
            }
        }
        .padding(.horizontal, 14)
        .frame(width: 132)
        .frame(maxHeight: .infinity)
        .background(Color.black)
    }

    @ViewBuilder
    private func utilityButtons(for model: CameraViewModel) -> some View {
        settingsAndTorch(for: model)
        mirrorAndExposure(for: model)
    }

    @ViewBuilder
    private func settingsAndTorch(for model: CameraViewModel) -> some View {
        Button { isShowingSettings = true } label: {
            Image(systemName: "gearshape")
        }
        .buttonStyle(CameraControlButtonStyle(size: 42))
        .accessibilityLabel("Settings")
        .accessibilityIdentifier("settingsButton")
        .disabled(model.isRecording)

        Button { model.toggleTorch() } label: {
            Image(systemName: model.status.isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill")
        }
        .buttonStyle(CameraControlButtonStyle(size: 42, isActive: model.status.isTorchOn))
        .disabled(!model.status.isTorchAvailable)
        .opacity(model.status.isTorchAvailable ? 1 : 0.35)
        .accessibilityLabel("Torch")
        .accessibilityIdentifier("torchButton")

    }

    @ViewBuilder
    private func mirrorAndExposure(for model: CameraViewModel) -> some View {
        Button { model.toggleMirror() } label: {
            Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
        }
        .buttonStyle(
            CameraControlButtonStyle(size: 42, isActive: settingsStore.settings.mirrorFrontCamera)
        )
        .accessibilityLabel("Mirror front camera")
        .accessibilityIdentifier("mirrorButton")

        Button {
            withAnimation(Theme.transition) { model.isExposureControlVisible.toggle() }
        } label: {
            Image(systemName: "sun.max")
        }
        .buttonStyle(CameraControlButtonStyle(size: 42, isActive: model.isExposureControlVisible))
        .accessibilityLabel("Exposure")
        .accessibilityIdentifier("exposureButton")
    }

    private func swapButton(for model: CameraViewModel) -> some View {
        Button { model.swapCameras() } label: {
            Image(systemName: "arrow.triangle.2.circlepath.camera")
        }
        .buttonStyle(CameraControlButtonStyle(size: 48))
        .accessibilityLabel("Swap cameras")
        .accessibilityIdentifier("swapButton")
    }

    /// The largest rectangle of the given aspect ratio that fits the container.
    private func stageSize(in container: CGSize, aspect: CGFloat) -> CGSize {
        guard container.width > 0, container.height > 0, aspect > 0 else { return .zero }

        let heightForFullWidth = container.width / aspect
        if heightForFullWidth <= container.height {
            return CGSize(width: container.width, height: heightForFullWidth)
        }
        return CGSize(width: container.height * aspect, height: container.height)
    }
}

struct GlucoBadge: View {
    let animated: Bool
    @State private var start = Date()

    var body: some View {
        if animated && !GlucoWave.shared.frames.isEmpty {
            TimelineView(.animation(minimumInterval: 1.0 / 15.0)) { context in
                let index = GlucoWave.index(at: context.date.timeIntervalSince(start))
                Image(decorative: GlucoWave.shared.frames[index], scale: 1)
                    .resizable().scaledToFit()
            }
        } else {
            Image("Gluco").resizable().scaledToFit()
        }
    }
}

private struct MovableGluco: View {
    let stage: CGSize
    let animated: Bool
    let placement: GlucoPlacement
    let editable: Bool
    let save: (GlucoPlacement) -> Void
    @GestureState private var translation: CGSize = .zero

    var body: some View {
        let current = placement.moved(by: editable ? translation : .zero, in: stage, animated: animated)
        let box = current.rect(in: stage, animated: animated)
        GlucoBadge(animated: animated)
            .frame(width: box.width, height: box.height)
            .opacity(current.opacity)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .global)
                    .updating($translation) { value, state, _ in state = value.translation }
                    .onEnded { value in
                        guard editable else { return }
                        save(placement.moved(by: value.translation, in: stage, animated: animated))
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Gluco position")
            .accessibilityAction(named: "Top left") { move(0, 0) }
            .accessibilityAction(named: "Top right") { move(1, 0) }
            .accessibilityAction(named: "Bottom left") { move(0, 1) }
            .accessibilityAction(named: "Bottom right") { move(1, 1) }
            .accessibilityHidden(!editable)
            .allowsHitTesting(editable)
            .position(x: box.midX, y: box.midY)
    }

    private func move(_ x: CGFloat, _ y: CGFloat) {
        guard editable else { return }
        var result = placement
        result.x = x
        result.y = y
        save(result)
    }
}

// Owned by the camera screen so switching to the screen recorder keeps our place.
@MainActor @Observable
private final class PromptPlayback {
    var fraction = 0.0
    var paused = false
    func restart() {
        fraction = 0
        paused = false
    }
}

private struct CameraPrompt: View {
    let reader: PromptPlayback
    let recording: Bool
    let compact: Bool
    @AppStorage("prompt.script") private var script = ""
    @AppStorage("prompt.speed") private var speed = 26.0
    @AppStorage("prompt.size") private var size = 23.0
    @AppStorage("prompt.opacity") private var opacity = 0.68
    @State private var height = 0.0

    private var distance: Double { max(0, height - size * 1.35) }
    private var playing: Bool {
        recording && !reader.paused && reader.fraction < 1 && distance > 0
    }

    var body: some View {
        if !script.isEmpty {
            VStack(spacing: 0) {
                Text(script)
                    .font(.custom("InstrumentSans-SemiBold", fixedSize: size))
                    .lineSpacing(4)
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 2, y: 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                    .offset(y: recording ? -distance * reader.fraction : 0)
                    .frame(height: min(compact ? 84 : 158, size * (compact ? 2.6 : 5.2)), alignment: .top)
                    .clipped()
                    .padding(.horizontal, 14).padding(.top, 9)
                    .allowsHitTesting(false)
                if recording {
                    HStack(spacing: 4) {
                        Button { reader.restart() } label: {
                            Image(systemName: "backward.end.fill").frame(width: 44, height: 44)
                        }.accessibilityLabel("Restart script")
                        Slider(value: Binding(get: { reader.fraction }, set: { reader.fraction = $0 }),
                               in: 0...1, onEditingChanged: { dragging in
                            if dragging { reader.paused = true }
                        })
                        .tint(Theme.teal).accessibilityLabel("Script position")
                        Button {
                            if reader.fraction >= 1 { reader.restart() }
                            else { reader.paused.toggle() }
                        } label: {
                            Image(systemName: playing ? "pause.fill" : "play.fill")
                                .frame(width: 44, height: 44)
                        }.accessibilityLabel(playing ? "Pause script" : "Play script")
                    }
                    .buttonStyle(.plain).foregroundStyle(.white)
                    .shadow(color: .black, radius: 2)
                } else {
                    Color.clear.frame(height: 8).allowsHitTesting(false)
                }
            }
            .background(Color.black.opacity(opacity), in: RoundedRectangle(cornerRadius: 16))
            .onChange(of: script) { _, _ in reader.restart() }
            .task(id: playing) {
                guard playing else { return }
                var last = ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                    guard !Task.isCancelled, playing else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    reader.fraction = min(1, reader.fraction + min(now - last, 0.12) * speed / distance)
                    last = now
                }
            }
        }
    }
}
