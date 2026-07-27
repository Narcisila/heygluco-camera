import SwiftUI

/// The readouts that sit over the preview: recording state, elapsed time,
/// remaining storage and any active warnings.
struct RecordingHUD: View {

    var isRecording: Bool
    var duration: String
    var storageSummary: String
    var thermalState: ThermalLevel
    var droppedFrames: Int
    var negotiated: NegotiatedConfiguration

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                recordingPill
                Spacer(minLength: 0)
                qualityPill
            }

            HStack(spacing: 10) {
                storagePill
                Spacer(minLength: 0)
                if isRecording, droppedFrames > 0 {
                    droppedFramesPill
                }
                if let warning = thermalState.message, thermalState.shouldWarnUser {
                    warningPill(warning)
                }
            }
        }
        .animation(Theme.transition, value: isRecording)
        .animation(Theme.transition, value: thermalState)
        .animation(Theme.transition, value: droppedFrames > 0)
    }

    /// Surfaced rather than hidden: dropped frames mean the device cannot
    /// sustain the chosen settings, and the fix — a lower resolution or frame
    /// rate — is something only the user can decide to make.
    private var droppedFramesPill: some View {
        HStack(spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10, weight: .semibold))
            Text("\(droppedFrames) dropped")
        }
        .hudCapsule()
        .foregroundStyle(.orange)
        .accessibilityIdentifier("droppedFramesBadge")
        .accessibilityLabel("\(droppedFrames) frames dropped — try a lower resolution or frame rate")
    }

    @ViewBuilder
    private var recordingPill: some View {
        if isRecording {
            HStack(spacing: 7) {
                PulsingDot()
                Text(duration)
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            .hudCapsule()
            .accessibilityIdentifier("recordingTimer")
            .accessibilityLabel("Recording, \(duration)")
            .transition(.scale(scale: 0.85).combined(with: .opacity))
        }
    }

    private var qualityPill: some View {
        Text("\(negotiated.quality.displayName) · \(negotiated.frameRate)")
            .hudCapsule()
            .accessibilityIdentifier("qualityBadge")
            .accessibilityLabel(
                "Recording at \(negotiated.quality.displayName), \(negotiated.frameRate) frames per second"
            )
    }

    private var storagePill: some View {
        HStack(spacing: 5) {
            Image(systemName: "internaldrive")
                .font(.system(size: 10, weight: .semibold))
            Text(storageSummary)
        }
        .hudCapsule()
        .accessibilityIdentifier("storageBadge")
        .accessibilityLabel("Storage remaining: \(storageSummary)")
    }

    private func warningPill(_ message: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "thermometer.high")
                .font(.system(size: 10, weight: .semibold))
            Text(thermalState == .critical ? "Too hot" : "Warm")
        }
        .hudCapsule()
        .foregroundStyle(thermalState == .critical ? Theme.recordRed : .orange)
        .accessibilityLabel(message)
    }
}

/// The pulsing red dot beside the timer.
///
/// Animation starts in `onAppear` rather than being driven by a repeating timer,
/// so it costs nothing while idle and stops the moment the view goes away.
private struct PulsingDot: View {
    @State private var isDimmed = false

    var body: some View {
        Circle()
            .fill(Theme.recordRed)
            .frame(width: 9, height: 9)
            .opacity(isDimmed ? 0.35 : 1)
            .onAppear {
                withAnimation(Theme.pulse) { isDimmed = true }
            }
            .accessibilityHidden(true)
    }
}
