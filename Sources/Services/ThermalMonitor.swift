import Foundation
import Observation
import UIKit

/// Watches thermal state and battery level, the two ambient conditions that can
/// force a running MultiCam session to back off.
///
/// Both are cheap notification-driven properties — no polling — so this can stay
/// alive for the whole app lifetime.
@MainActor
@Observable
final class DeviceConditionMonitor {

    private(set) var thermalState: ThermalLevel
    private(set) var batteryLevel: Float
    private(set) var isLowPowerModeEnabled: Bool

    /// Below this the app warns before starting a long recording.
    static let lowBatteryThreshold: Float = 0.10

    @ObservationIgnored private var observers: NotificationObserverBag?

    init() {
        thermalState = ThermalLevel(ProcessInfo.processInfo.thermalState)
        isLowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
        UIDevice.current.isBatteryMonitoringEnabled = true
        batteryLevel = UIDevice.current.batteryLevel

        startObserving()
    }

    /// `true` when the battery is low *and* not charging — a recording started
    /// now stands a real chance of being cut short.
    var isBatteryCritical: Bool {
        guard batteryLevel >= 0 else { return false } // -1 means "unknown"
        let state = UIDevice.current.batteryState
        guard state != .charging, state != .full else { return false }
        return batteryLevel <= Self.lowBatteryThreshold
    }

    /// The recording should be stopped to protect the device.
    var mustStopRecording: Bool {
        thermalState == .critical
    }

    /// Quality should be quietly reduced, but recording can continue.
    var shouldReduceQuality: Bool {
        thermalState >= .serious
    }

    /// One observer for all three notifications — each simply re-reads the
    /// current state, so there is nothing to gain from separate handlers.
    ///
    /// The observers are registered on `.main`, which is what makes
    /// `MainActor.assumeIsolated` sound here rather than merely convenient.
    private func startObserving() {
        observers = NotificationObserverBag(
            observing: [
                ProcessInfo.thermalStateDidChangeNotification,
                .NSProcessInfoPowerStateDidChange,
                UIDevice.batteryLevelDidChangeNotification,
                UIDevice.batteryStateDidChangeNotification,
            ]
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshConditions()
            }
        }
    }

    private func refreshConditions() {
        let level = ThermalLevel(ProcessInfo.processInfo.thermalState)
        if level != thermalState {
            Log.services.notice("Thermal state → \(String(describing: level), privacy: .public)")
            thermalState = level
        }
        isLowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
        batteryLevel = UIDevice.current.batteryLevel
    }
}

extension ThermalLevel {
    init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .nominal
        }
    }
}
