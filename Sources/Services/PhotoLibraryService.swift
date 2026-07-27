import Foundation
import Photos

/// Saves finished recordings into the user's photo library.
///
/// Uses **add-only** authorization: the app never needs to read the library, and
/// asking for less makes the permission prompt an easy yes. The cost is that
/// custom albums are unavailable — creating one requires read-write access —
/// so recordings land in Recents like any other capture.
struct PhotoLibraryService: Sendable {

    /// Adds a video file to the photo library.
    ///
    /// - Parameters:
    ///   - url: a file already fully written and closed.
    ///   - deletingSource: remove the local copy once the library has taken
    ///     ownership. `shouldMoveFile` already hands the file over, so this is
    ///     only a belt-and-braces cleanup for the failure path.
    /// - Throws: ``RecordingError/photoLibraryDenied`` or
    ///   ``RecordingError/photoLibrarySaveFailed(_:)``.
    func save(videoAt url: URL, deletingSource: Bool = true) async throws(RecordingError) {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw .photoLibraryDenied
        }

        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                // Hands the file to Photos without an intermediate copy — which
                // matters when the file is a multi-gigabyte 4K recording.
                options.shouldMoveFile = deletingSource
                request.addResource(with: .video, fileURL: url, options: options)
            }
            Log.services.info("Saved \(url.lastPathComponent, privacy: .public) to Photos")
        } catch {
            throw .photoLibrarySaveFailed(error.localizedDescription)
        }
    }

    /// Saves several files, returning the ones that failed rather than aborting.
    ///
    /// A partial failure — say the merged file saves but an individual stream
    /// does not — should never lose the recordings that *did* work.
    func save(videosAt urls: [URL]) async -> [(url: URL, error: RecordingError)] {
        var failures: [(url: URL, error: RecordingError)] = []
        for url in urls {
            do {
                try await save(videoAt: url)
            } catch {
                Log.services.error(
                    "Failed to save \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
                failures.append((url, error))
            }
        }
        return failures
    }
}
