import CoreGraphics
import Foundation
import Observation
import UIKit

/// Tracks the interface orientation and converts it to the clockwise rotation
/// angle AVFoundation wants.
///
/// The interface orientation — not the raw device orientation — is the right
/// signal here. This app's UI rotates with the phone, so what the user sees on
/// screen *is* the interface orientation, and driving both the preview and the
/// recording from it is what keeps the file matching the preview. Raw device
/// orientation would also report face-up and face-down, which mean nothing for
/// framing.
@MainActor
@Observable
final class InterfaceOrientationTracker {

    /// Clockwise rotation in degrees for `AVCaptureConnection.videoRotationAngle`.
    private(set) var videoRotationAngle: CGFloat = 90

    /// `true` when the interface is in either landscape orientation.
    private(set) var isLandscape = false

    @ObservationIgnored private var observers: NotificationObserverBag?

    init() {
        refresh()
        observers = NotificationObserverBag(
            observing: [UIDevice.orientationDidChangeNotification]
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
            }
        }
    }

    func refresh() {
        let orientation = Self.currentInterfaceOrientation()
        videoRotationAngle = Self.rotationAngle(for: orientation)
        isLandscape = orientation.isLandscape
    }

    /// Maps an interface orientation to AVFoundation's rotation angle.
    ///
    /// The angles are AVFoundation's convention, in which `landscapeRight`
    /// (home indicator on the right, camera top-left) is the zero point and the
    /// sensor's native orientation.
    static func rotationAngle(for orientation: UIInterfaceOrientation) -> CGFloat {
        switch orientation {
        case .portrait: 90
        case .portraitUpsideDown: 270
        case .landscapeLeft: 180
        case .landscapeRight: 0
        case .unknown: 90
        @unknown default: 90
        }
    }

    private static func currentInterfaceOrientation() -> UIInterfaceOrientation {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first

        return scene?.interfaceOrientation ?? .portrait
    }
}
