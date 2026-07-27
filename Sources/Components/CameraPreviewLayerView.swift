import AVFoundation
import SwiftUI
import UIKit

/// Hosts one `AVCaptureVideoPreviewLayer` inside SwiftUI.
///
/// The previews go through capture *preview layers* rather than being rendered
/// from the sample buffers the recorder sees. That is the single biggest reason
/// this app can hold 60 fps on both cameras without cooking the phone: the
/// preview path is handled by the display pipeline and costs essentially no CPU,
/// where drawing every frame ourselves would double the work already being done
/// for the recording.
///
/// The cost of that choice is that preview and recording are two separate paths
/// which could drift apart geometrically. They do not, because both are laid out
/// from the same ``LayoutSolver`` solution and both use aspect-fill.
struct CameraPreviewLayerView: UIViewRepresentable {

    let previewLayer: AVCaptureVideoPreviewLayer

    func makeUIView(context: Context) -> PreviewHostView {
        let view = PreviewHostView()
        view.backgroundColor = .black
        view.attach(previewLayer)
        return view
    }

    func updateUIView(_ uiView: PreviewHostView, context: Context) {
        uiView.attach(previewLayer)
    }

    /// A plain `UIView` whose only job is to keep the preview layer exactly the
    /// size of its bounds.
    ///
    /// `layoutSubviews` sets the frame without an implicit animation: CALayer
    /// animates geometry changes by default, which during a device rotation
    /// shows up as the video sliding into place a beat behind the interface.
    final class PreviewHostView: UIView {
        private weak var attachedLayer: AVCaptureVideoPreviewLayer?

        func attach(_ layer: AVCaptureVideoPreviewLayer) {
            guard attachedLayer !== layer else { return }
            attachedLayer?.removeFromSuperlayer()

            layer.videoGravity = .resizeAspectFill
            layer.frame = bounds
            self.layer.addSublayer(layer)
            attachedLayer = layer
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let attachedLayer else { return }

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            attachedLayer.frame = bounds
            CATransaction.commit()
        }
    }
}

/// A stand-in shown wherever a real preview cannot exist — the Simulator, UI
/// tests, and SwiftUI previews.
///
/// Deliberately not a plain black rectangle: the two cameras get visibly
/// different treatments so that layout, mirroring and picture-in-picture
/// placement can all be verified at a glance without hardware.
struct PlaceholderPreviewView: View {
    let source: CameraSource

    var body: some View {
        ZStack {
            LinearGradient(
                colors: source == .front
                    ? [Color(red: 0.16, green: 0.14, blue: 0.34), Color(red: 0.32, green: 0.20, blue: 0.52)]
                    : [Color(red: 0.10, green: 0.18, blue: 0.24), Color(red: 0.14, green: 0.32, blue: 0.38)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            VStack(spacing: 8) {
                Image(systemName: source.symbolName)
                    .font(.system(size: 28, weight: .light))
                Text(source.displayName)
                    .font(.system(.caption, design: .rounded, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(0.55))
        }
        .accessibilityIdentifier("preview.\(source.rawValue)")
    }
}
