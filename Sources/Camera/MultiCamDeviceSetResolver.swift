import AVFoundation
import Foundation

/// Works out which front/rear camera pairs this particular device can actually
/// run at the same time.
///
/// Support is genuinely per-model and cannot be inferred from the chip or the
/// iOS version: `supportedMultiCamDeviceSets` is the only authority. On several
/// iPhones the ultra-wide and the front camera cannot be paired even though each
/// works fine alongside the wide camera, so the lens picker has to be built from
/// this and not from "which lenses exist".
struct MultiCamDeviceSetResolver {

    /// A front camera and a rear camera that may run simultaneously.
    struct DevicePair {
        var front: AVCaptureDevice
        var rear: AVCaptureDevice
        var lens: CameraLens
    }

    /// Discrete rear cameras only — the virtual `.builtInDualCamera` and
    /// `.builtInTripleCamera` devices are not usable in a MultiCam session.
    private static let rearDeviceTypes: [AVCaptureDevice.DeviceType] = [
        .builtInWideAngleCamera,
        .builtInUltraWideCamera,
        .builtInTelephotoCamera,
    ]

    private let discoverySession: AVCaptureDevice.DiscoverySession

    init() {
        discoverySession = AVCaptureDevice.DiscoverySession(
            deviceTypes: Self.rearDeviceTypes + [.builtInWideAngleCamera],
            mediaType: .video,
            position: .unspecified
        )
    }

    /// Every rear lens that can be paired with the front camera on this device,
    /// widest first, each labelled with its true zoom multiplier.
    func availablePairs() -> [DevicePair] {
        guard let front = frontCamera() else { return [] }

        let supportedSets = discoverySession.supportedMultiCamDeviceSets
        let rearCameras = discoverySession.devices.filter { $0.position == .back }

        return rearCameras.compactMap { rear -> DevicePair? in
            guard let lens = CameraLens(deviceType: rear.deviceType) else { return nil }
            let pair: Set<AVCaptureDevice> = [front, rear]
            guard supportedSets.contains(where: { $0.isSuperset(of: pair) }) else {
                Log.capture.debug(
                    "Rear \(lens.rawValue, privacy: .public) cannot pair with the front camera on this device"
                )
                return nil
            }
            return DevicePair(front: front, rear: rear, lens: lens)
        }
        .sorted { $0.lens.sortOrder < $1.lens.sortOrder }
    }

    /// The pair for a specific lens, falling back to the wide camera — the one
    /// lens every MultiCam-capable iPhone can pair — and then to whatever is
    /// available.
    func pair(preferring lens: CameraLens) -> DevicePair? {
        let pairs = availablePairs()
        return pairs.first { $0.lens == lens }
            ?? pairs.first { $0.lens == .wide }
            ?? pairs.first
    }

    /// Builds the lens picker's contents, deriving each zoom label from the
    /// hardware's field of view relative to the wide camera.
    ///
    /// Deriving it beats a hardcoded model table: a 5× telephoto and a 3× one
    /// both report `.builtInTelephotoCamera`, and the label should tell the
    /// truth about the phone in the user's hand.
    func lensOptions(from pairs: [DevicePair]) -> [LensOption] {
        let wideFieldOfView = pairs.first { $0.lens == .wide }?.rear.activeFormat.videoFieldOfView

        return pairs.map { pair in
            LensOption(lens: pair.lens, shortLabel: label(for: pair, wideFieldOfView: wideFieldOfView))
        }
    }

    private func label(for pair: DevicePair, wideFieldOfView: Float?) -> String {
        guard pair.lens != .wide else { return "1×" }
        guard let wideFieldOfView, wideFieldOfView > 0 else {
            return pair.lens.fallbackShortLabel
        }

        // Field of view scales roughly inversely with focal length, which is
        // close enough for a UI label — and it is rounded to a half step, so a
        // small error never shows up as "4.7×".
        let ratio = wideFieldOfView / pair.rear.activeFormat.videoFieldOfView
        guard ratio.isFinite, ratio > 0 else { return pair.lens.fallbackShortLabel }

        let rounded = (Double(ratio) * 2).rounded() / 2
        if rounded < 1 {
            return String(format: "%.1f×", rounded)
        }
        return rounded == rounded.rounded()
            ? String(format: "%.0f×", rounded)
            : String(format: "%.1f×", rounded)
    }

    private func frontCamera() -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
    }
}
