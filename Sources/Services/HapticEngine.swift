import Foundation
import UIKit

/// Thin wrapper over `UIFeedbackGenerator` that honours the user's haptics
/// preference and pre-warms the Taptic Engine.
///
/// Pre-warming matters for the record button: an un-prepared generator can add
/// tens of milliseconds before the tap is felt, which reads as lag on the one
/// control the user cares most about.
@MainActor
final class HapticEngine {

    /// Set from ``AppSettings/hapticsEnabled``. When `false` every call is a no-op.
    var isEnabled: Bool = true

    private let impactLight = UIImpactFeedbackGenerator(style: .light)
    private let impactMedium = UIImpactFeedbackGenerator(style: .medium)
    private let impactRigid = UIImpactFeedbackGenerator(style: .rigid)
    private let selection = UISelectionFeedbackGenerator()
    private let notification = UINotificationFeedbackGenerator()

    init(isEnabled: Bool = true) {
        self.isEnabled = isEnabled
    }

    /// Warms the engine ahead of an expected interaction.
    func prepare() {
        guard isEnabled else { return }
        impactMedium.prepare()
        impactRigid.prepare()
        selection.prepare()
    }

    /// Recording started — a firm, unmistakable thump.
    func recordingStarted() {
        guard isEnabled else { return }
        impactRigid.impactOccurred(intensity: 1.0)
    }

    /// Recording stopped.
    func recordingStopped() {
        guard isEnabled else { return }
        impactMedium.impactOccurred(intensity: 0.9)
    }

    /// Layout, lens or size changed.
    func selectionChanged() {
        guard isEnabled else { return }
        selection.selectionChanged()
    }

    /// The picture-in-picture window snapped to a new position or size.
    func windowSnapped() {
        guard isEnabled else { return }
        impactLight.impactOccurred(intensity: 0.7)
    }

    /// The file was saved to Photos.
    func success() {
        guard isEnabled else { return }
        notification.notificationOccurred(.success)
    }

    /// Something the user needs to know about failed.
    func failure() {
        guard isEnabled else { return }
        notification.notificationOccurred(.error)
    }

    /// A soft warning, e.g. thermal pressure.
    func warning() {
        guard isEnabled else { return }
        notification.notificationOccurred(.warning)
    }
}
