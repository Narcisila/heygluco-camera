import Foundation

/// Display formatting shared across the HUD and settings.
///
/// Everything here is a pure function over value types. The older
/// `ByteCountFormatter`/`DateFormatter` classes are avoided deliberately: they
/// are not `Sendable`, so caching one in a `static let` is a data race under
/// Swift 6, and constructing one per call would be wasteful on a timer that
/// ticks ten times a second.
enum Formatters {

    /// `MM:SS`, or `H:MM:SS` once the recording passes an hour.
    static func recordingDuration(_ interval: TimeInterval) -> String {
        let total = max(0, interval.rounded(.down))
        let seconds = Int(total) % 60
        let minutes = (Int(total) / 60) % 60
        let hours = Int(total) / 3600

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    /// Human-readable free space, e.g. `"42.3 GB"`.
    ///
    /// Restricted to GB and MB so the readout never flickers between units while
    /// a recording eats into the remaining space.
    static func storage(_ bytes: Int64) -> String {
        max(0, bytes).formatted(
            .byteCount(style: .file, allowedUnits: [.gb, .mb], spellsOutZero: false)
        )
    }

    /// Roughly how long the remaining free space will last at a given bit rate.
    ///
    /// - Parameters:
    ///   - availableBytes: free space in bytes.
    ///   - bitsPerSecond: combined bit rate of every file being written.
    /// - Returns: a coarse string such as `"~1h 20m"`, or `nil` when the inputs
    ///   are not meaningful yet.
    static func remainingRecordingTime(availableBytes: Int64, bitsPerSecond: Int) -> String? {
        guard availableBytes > 0, bitsPerSecond > 0 else { return nil }

        let seconds = Double(availableBytes) * 8 / Double(bitsPerSecond)
        guard seconds.isFinite, seconds >= 1 else { return nil }

        let totalMinutes = Int(seconds / 60)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60

        if hours > 0 {
            return "~\(hours)h \(minutes)m"
        }
        if totalMinutes > 0 {
            return "~\(totalMinutes)m"
        }
        return "~\(Int(seconds))s"
    }

    /// Signed EV label for the exposure slider, e.g. `"+1.3 EV"`.
    static func exposureBias(_ value: Float) -> String {
        String(format: "%+.1f EV", value)
    }

    /// A filename-safe timestamp, e.g. `"2026-07-27_14-32-08"`.
    ///
    /// Built straight from date components rather than a `DateFormatter`, so the
    /// result is fixed-width, sorts chronologically as plain text, and never
    /// picks up the user's calendar, locale or numbering system — a Buddhist or
    /// Hindi-numeral calendar would otherwise produce filenames that neither
    /// sort nor round-trip.
    static func fileTimestamp(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current

        let parts = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date
        )
        return String(
            format: "%04d-%02d-%02d_%02d-%02d-%02d",
            parts.year ?? 0,
            parts.month ?? 0,
            parts.day ?? 0,
            parts.hour ?? 0,
            parts.minute ?? 0,
            parts.second ?? 0
        )
    }
}
