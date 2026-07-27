import Foundation
import Observation
import UIKit

/// Long-lived, app-wide services, created once and injected into the view tree.
///
/// Every stored property is a `let`, so there is genuinely nothing here for
/// SwiftUI to track — the `@Observable` conformance exists only because
/// `View.environment(_:)` requires it. The individual services are observable in
/// their own right, and views depend on exactly the ones they read.
@MainActor
@Observable
final class AppEnvironment {

    let settings: SettingsStore
    let permissions: PermissionService
    let storage: StorageMonitor
    let conditions: DeviceConditionMonitor
    let haptics: HapticEngine
    let fileStore: RecordingFileStore
    let photoLibrary: PhotoLibraryService

    init(
        settings: SettingsStore = SettingsStore(),
        permissions: PermissionService = PermissionService(),
        storage: StorageMonitor = StorageMonitor(),
        conditions: DeviceConditionMonitor = DeviceConditionMonitor(),
        fileStore: RecordingFileStore = RecordingFileStore(),
        photoLibrary: PhotoLibraryService = PhotoLibraryService()
    ) {
        self.settings = settings
        self.permissions = permissions
        self.storage = storage
        self.conditions = conditions
        self.fileStore = fileStore
        self.photoLibrary = photoLibrary
        self.haptics = HapticEngine(isEnabled: settings.settings.hapticsEnabled)
    }

    /// One-time startup work: make sure the recordings directory exists and drop
    /// any zero-length files left behind by a crash mid-recording.
    func performStartupMaintenance() {
        do {
            try fileStore.prepareDirectory()
        } catch {
            Log.services.error("Could not create recordings directory: \(error.localizedDescription, privacy: .public)")
        }
        fileStore.purgeIncompleteFiles()
        storage.refresh()
    }

    /// Keeps the display awake while recording, if the user asked for it.
    ///
    /// Scoped tightly to the recording itself — leaving the idle timer disabled
    /// after a recording ends is a classic way to quietly drain a battery.
    func setIdleTimerDisabled(_ disabled: Bool) {
        let shouldDisable = disabled && settings.settings.keepScreenAwakeWhileRecording
        guard UIApplication.shared.isIdleTimerDisabled != shouldDisable else { return }
        UIApplication.shared.isIdleTimerDisabled = shouldDisable
    }
}
