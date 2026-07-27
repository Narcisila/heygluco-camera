import AVFoundation
import Foundation
import Observation
import Photos
import UIKit

/// Tri-state authorization, collapsed from the three different AVFoundation and
/// Photos enums into one shape the UI can switch over.
enum PermissionStatus: Equatable, Sendable {
    case notDetermined
    case granted
    /// Denied or restricted — either way the only route forward is Settings.
    case denied

    var isGranted: Bool { self == .granted }
}

/// Camera, microphone and photo-library authorization.
///
/// Camera and microphone are hard requirements: without both, there is nothing
/// to show and nothing to record. Photo-library *add* access is soft — a denied
/// library still lets the user record, and the files stay in the app's documents
/// directory so nothing is lost.
@MainActor
@Observable
final class PermissionService {

    private(set) var camera: PermissionStatus = .notDetermined
    private(set) var microphone: PermissionStatus = .notDetermined
    private(set) var photoLibraryAdd: PermissionStatus = .notDetermined

    /// Whether the app has everything it needs to start the capture session.
    var hasCaptureEssentials: Bool {
        camera.isGranted && microphone.isGranted
    }

    /// `true` once the user has answered both essential prompts, either way.
    var hasAnsweredEssentials: Bool {
        camera != .notDetermined && microphone != .notDetermined
    }

    init() {
        refresh()
    }

    /// Re-reads the current authorization state, e.g. after returning from Settings.
    func refresh() {
        guard !LaunchArgument.grantPermissions.isPresent else {
            camera = .granted
            microphone = .granted
            photoLibraryAdd = .granted
            return
        }
        camera = Self.status(AVCaptureDevice.authorizationStatus(for: .video))
        microphone = Self.recordPermissionStatus()
        photoLibraryAdd = Self.status(PHPhotoLibrary.authorizationStatus(for: .addOnly))
    }

    /// Prompts for camera then microphone, in that order.
    ///
    /// Sequential rather than concurrent on purpose: iOS queues simultaneous
    /// prompts, and the user sees a less confusing flow when the camera dialog
    /// resolves before the microphone one appears.
    func requestCaptureEssentials() async {
        if camera == .notDetermined {
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            camera = granted ? .granted : .denied
        }
        if microphone == .notDetermined {
            let granted = await Self.requestRecordPermission()
            microphone = granted ? .granted : .denied
        }
        Log.services.info(
            "Capture permissions — camera: \(String(describing: self.camera), privacy: .public), mic: \(String(describing: self.microphone), privacy: .public)"
        )
    }

    /// Requests add-only photo-library access, the narrowest scope that lets the
    /// app save a recording without being able to read the user's library.
    @discardableResult
    func requestPhotoLibraryAdd() async -> PermissionStatus {
        guard photoLibraryAdd == .notDetermined else { return photoLibraryAdd }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        photoLibraryAdd = Self.status(status)
        return photoLibraryAdd
    }

    /// Opens this app's page in Settings, the only way out of a denied state.
    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - Bridging

    private static func status(_ status: AVAuthorizationStatus) -> PermissionStatus {
        switch status {
        case .authorized: .granted
        case .notDetermined: .notDetermined
        case .denied, .restricted: .denied
        @unknown default: .denied
        }
    }

    private static func status(_ status: PHAuthorizationStatus) -> PermissionStatus {
        switch status {
        case .authorized, .limited: .granted
        case .notDetermined: .notDetermined
        case .denied, .restricted: .denied
        @unknown default: .denied
        }
    }

    private static func recordPermissionStatus() -> PermissionStatus {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: .granted
        case .undetermined: .notDetermined
        case .denied: .denied
        @unknown default: .denied
        }
    }

    /// Wraps the completion-handler API in a continuation.
    ///
    /// `AVAudioApplication` only vends a callback form, and its callback is not
    /// guaranteed to land on the main actor.
    private static func requestRecordPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }
}
