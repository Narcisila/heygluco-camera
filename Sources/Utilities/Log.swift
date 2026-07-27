import Foundation
import os

/// Central `os.Logger` instances.
///
/// Split by subsystem area so that `log stream --predicate 'category == "capture"'`
/// gives a usable trace on device — which matters here, because most of the
/// interesting failures only ever happen on real hardware.
enum Log {
    private static let subsystem = "com.sathyasankar.DualCamStudio"

    /// Session lifecycle, device discovery, format negotiation.
    static let capture = Logger(subsystem: subsystem, category: "capture")
    /// Asset writers, compositing, file output.
    static let recording = Logger(subsystem: subsystem, category: "recording")
    /// Permissions, Photos, storage, audio session.
    static let services = Logger(subsystem: subsystem, category: "services")
    /// View models and UI state transitions.
    static let ui = Logger(subsystem: subsystem, category: "ui")

    /// Signposter for measuring per-frame compositing cost in Instruments.
    static let signposter = OSSignposter(subsystem: subsystem, category: "performance")
}
