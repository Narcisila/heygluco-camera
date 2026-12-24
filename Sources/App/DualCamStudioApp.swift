import SwiftUI

@main
struct HeyGlucoCameraApp: App {

    @State private var environment = AppEnvironment()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(environment)
                .environment(environment.settings)
                .environment(environment.permissions)
                .environment(environment.storage)
                .environment(environment.conditions)
                .preferredColorScheme(.dark)
                .statusBarHidden()
                .persistentSystemOverlays(.hidden)
                .task {
                    environment.performStartupMaintenance()
                }
        }
    }
}

/// Launch arguments the UI test bundle uses to put the app into a deterministic
/// state. Reading them here keeps the knowledge in one place instead of
/// scattering `ProcessInfo` lookups through the view layer.
enum LaunchArgument: String {
    /// Run against ``MockCaptureEngine`` instead of real hardware, so the UI can
    /// be driven in the Simulator where `AVCaptureMultiCamSession` does not exist.
    case useMockCamera = "-DCSUseMockCamera"

    /// Start from factory-default settings rather than whatever is persisted, so
    /// a test never inherits state from the run before it.
    case resetSettings = "-DCSResetSettings"

    /// Report camera and microphone access as already granted.
    ///
    /// This skips the permission gate so tests can reach the camera screen
    /// without driving a system alert — which is the flakiest thing in any iOS
    /// UI test suite. Tests that care about the gate simply omit this flag.
    case grantPermissions = "-DCSGrantPermissions"

    var isPresent: Bool {
        ProcessInfo.processInfo.arguments.contains(rawValue)
    }

    static var isUITesting: Bool {
        LaunchArgument.useMockCamera.isPresent
    }
}
