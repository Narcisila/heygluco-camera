import Foundation
import Observation

/// Persists ``AppSettings`` and publishes changes to SwiftUI.
///
/// The whole settings struct is stored as a single JSON blob under one key.
/// That keeps writes atomic — there is no window in which half the user's
/// preferences are the new ones and half the old — and it makes the store
/// trivially testable against an ephemeral `UserDefaults` suite.
@MainActor
@Observable
final class SettingsStore {

    static let storageKey = "ro.heygluco.camera.settings.v2"

    var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            persist()
        }
    }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.settings = Self.load(from: defaults)
    }

    /// Restores every preference to its shipping default.
    func resetToDefaults() {
        settings = .default
    }

    /// Remembers where the user last left the picture-in-picture window.
    ///
    /// Called from a drag gesture, so it short-circuits when nothing moved to
    /// avoid a `UserDefaults` write per frame.
    func rememberPiPPlacement(_ placement: PiPPlacement) {
        guard settings.pipPlacement != placement else { return }
        settings.pipPlacement = placement
    }

    // MARK: - Persistence

    private func persist() {
        do {
            let data = try JSONEncoder().encode(settings)
            defaults.set(data, forKey: Self.storageKey)
        } catch {
            Log.services.error("Failed to persist settings: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func load(from defaults: UserDefaults) -> AppSettings {
        guard !LaunchArgument.resetSettings.isPresent else { return .default }
        let current = defaults.data(forKey: storageKey)
        guard let data = current ?? defaults.data(forKey: "com.sathyasankar.DualCamStudio.settings.v1") else { return .default }
        do {
            var result = try JSONDecoder().decode(AppSettings.self, from: data)
            if current == nil {
                result.defaultLayout = .solo
                result.defaultDominantCamera = .front
                result.saveIndividualStreams = false
                if let migrated = try? JSONEncoder().encode(result) {
                    defaults.set(migrated, forKey: storageKey)
                }
            }
            return result
        } catch {
            Log.services.error("Stored settings unreadable, falling back to defaults: \(error.localizedDescription, privacy: .public)")
            return .default
        }
    }
}
