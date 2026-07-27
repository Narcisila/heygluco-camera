import Foundation

/// Which of the (up to three) files a recording produces.
enum RecordingChannelKind: String, CaseIterable, Sendable {
    /// The composed picture-in-picture or split video — the one the user thinks
    /// of as "the recording".
    case merged
    /// Untouched front camera stream.
    case front
    /// Untouched rear camera stream.
    case rear

    var filenameSuffix: String {
        switch self {
        case .merged: "dualcam"
        case .front: "front"
        case .rear: "rear"
        }
    }

    var displayName: String {
        switch self {
        case .merged: String(localized: "Merged", comment: "Recording file kind")
        case .front: String(localized: "Front camera", comment: "Recording file kind")
        case .rear: String(localized: "Rear camera", comment: "Recording file kind")
        }
    }
}

/// Decides where recordings live on disk and cleans up after itself.
///
/// Files are written to `Documents/Recordings` rather than a temporary
/// directory: a recording that fails to reach Photos — because the user denied
/// access, or the save errored — must still be recoverable through the Files
/// app rather than silently purged by the system.
struct RecordingFileStore: Sendable {

    let directory: URL

    init(directory: URL = URL.documentsDirectory.appending(path: "Recordings", directoryHint: .isDirectory)) {
        self.directory = directory
    }

    /// Creates the recordings directory if needed. Safe to call repeatedly.
    func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// A unique, sortable URL for one channel of one recording.
    ///
    /// - Parameters:
    ///   - kind: which stream the file holds.
    ///   - date: the recording's start time, shared by every channel so the
    ///     three files of one take group together in a directory listing.
    func url(for kind: RecordingChannelKind, startedAt date: Date) -> URL {
        let stamp = Formatters.fileTimestamp(for: date)
        return directory.appending(path: "\(stamp)_\(kind.filenameSuffix).mov")
    }

    /// Removes a file, ignoring "it was not there" — the common case after
    /// Photos has already moved it.
    func removeIfPresent(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            Log.services.error("Could not remove \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Deletes leftovers from recordings that crashed before finalizing.
    ///
    /// A `.mov` whose `moov` atom was never written is unplayable, so keeping it
    /// only wastes space and confuses the user. Anything older than the grace
    /// period that is still zero-length is treated as such a leftover.
    func purgeIncompleteFiles(olderThan graceInterval: TimeInterval = 60) {
        let manager = FileManager.default
        guard let contents = try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let cutoff = Date().addingTimeInterval(-graceInterval)
        for url in contents {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize,
                  let modified = values.contentModificationDate
            else { continue }

            if size == 0, modified < cutoff {
                removeIfPresent(url)
                Log.services.notice("Purged empty recording \(url.lastPathComponent, privacy: .public)")
            }
        }
    }

    /// Total bytes currently held by finished-but-unsaved recordings.
    func retainedBytes() -> Int64 {
        let manager = FileManager.default
        guard let contents = try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        return contents.reduce(into: Int64(0)) { total, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            total += Int64(size)
        }
    }
}
