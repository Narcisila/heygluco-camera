import SwiftUI

/// Decides what the user sees: the permission gate, an unsupported-device
/// explanation, or the camera itself.
///
/// Keeping this decision in one place means the camera screen never has to
/// render a "no permission" state — by the time it appears, capture is possible.
struct RootView: View {

    @Environment(PermissionService.self) private var permissions
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if permissions.hasCaptureEssentials {
                CameraScreen()
            } else {
                PermissionGateView()
            }
        }
        .animation(.smooth(duration: 0.3), value: permissions.hasCaptureEssentials)
        .background(Color.black)
        .onChange(of: scenePhase) { _, phase in
            // Returning from Settings is the only way a denied permission can
            // become granted, and it produces no notification of its own.
            if phase == .active {
                permissions.refresh()
            }
        }
    }
}
