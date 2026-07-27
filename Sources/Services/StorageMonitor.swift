import Foundation
import Observation

/// Tracks free space on the volume recordings are written to.
///
/// Uses `volumeAvailableCapacityForImportantUsageKey`, which reports the space
/// iOS would make available by purging caches — the honest number for "can I
/// record right now", and typically several gigabytes larger than the naive
/// `volumeAvailableCapacityKey`.
@MainActor
@Observable
final class StorageMonitor {

    /// Free bytes as of the last refresh.
    private(set) var availableBytes: Int64

    /// Refuse to start a recording with less headroom than this.
    ///
    /// 600 MB covers a minute of 4K plus the slack `AVAssetWriter` needs to
    /// finalize the moov atom without the write failing halfway.
    ///
    /// `nonisolated` because it is a constant: the surrounding type is on the
    /// main actor for its observable state, which says nothing about a number.
    nonisolated static let minimumFreeBytesToRecord: Int64 = 600 * 1_024 * 1_024

    /// Stop an in-flight recording when free space falls below this, so the file
    /// can still be finalized rather than truncated.
    nonisolated static let criticalFreeBytes: Int64 = 250 * 1_024 * 1_024

    /// `nonisolated(unsafe)` so `deinit` — which is never actor-isolated — can
    /// cancel the poll. Every read and write happens on the main actor, and
    /// `Task.cancel()` is itself thread-safe, so the escape hatch is sound.
    @ObservationIgnored nonisolated(unsafe) private var pollTask: Task<Void, Never>?

    init() {
        availableBytes = Self.currentAvailableBytes()
    }

    deinit {
        pollTask?.cancel()
    }

    var hasRoomToRecord: Bool {
        availableBytes >= Self.minimumFreeBytesToRecord
    }

    var isCriticallyLow: Bool {
        availableBytes < Self.criticalFreeBytes
    }

    var formattedAvailable: String {
        Formatters.storage(availableBytes)
    }

    func refresh() {
        availableBytes = Self.currentAvailableBytes()
    }

    /// Polls while a recording is running so the HUD counts down and the
    /// coordinator can bail out before the disk actually fills.
    ///
    /// - Parameter interval: seconds between samples. Two seconds is frequent
    ///   enough to catch a fill and cheap enough to ignore.
    func startPolling(every interval: Duration = .seconds(2)) {
        stopPolling()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                self?.refresh()
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Estimated bytes needed for `seconds` of recording at a given bit rate.
    nonisolated static func estimatedBytes(seconds: Double, bitsPerSecond: Int) -> Int64 {
        Int64((Double(bitsPerSecond) / 8 * seconds).rounded())
    }

    private static func currentAvailableBytes() -> Int64 {
        let url = URL.documentsDirectory
        do {
            let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            return values.volumeAvailableCapacityForImportantUsage ?? 0
        } catch {
            Log.services.error("Could not read free space: \(error.localizedDescription, privacy: .public)")
            return 0
        }
    }
}
