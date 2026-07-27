import SwiftUI

@main
struct DualCamStudioApp: App {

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
    /// Start from factory-default settings rather than whatever is persisted.
    case resetSettings = "-DCSResetSettings"

    var isPresent: Bool {
        ProcessInfo.processInfo.arguments.contains(rawValue)
    }

    static var isUITesting: Bool {
        LaunchArgument.useMockCamera.isPresent
    }
}
