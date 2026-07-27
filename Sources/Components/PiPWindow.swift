import SwiftUI

/// The floating picture-in-picture window.
///
/// Draggable, tappable to cycle through three sizes, and clamped so it can never
/// be pushed off screen. Position is stored as a normalized centre point rather
/// than an offset in points, so it survives rotation and size changes — the
/// window keeps its *relative* place on screen instead of drifting into a corner
/// every time the device turns.
struct PiPWindow<Content: View>: View {

    var placement: VideoPlacement
    var containerSize: CGSize
    var isRecording: Bool
    var onMove: (CGPoint) -> Void
    var onCycleSize: () -> Void
    @ViewBuilder var content: () -> Content

    /// Live drag translation, applied on top of the committed position and
    /// cleared when the gesture ends.
    @State private var dragTranslation: CGSize = .zero
    @State private var isDragging = false

    private var frame: CGRect { placement.rect(in: containerSize) }
    private var cornerRadius: CGFloat { placement.cornerRadius(in: containerSize) }

    private var containerAspect: CGFloat {
        guard containerSize.height > 0 else { return 1 }
        return containerSize.width / containerSize.height
    }

    var body: some View {
        content()
            .frame(width: frame.width, height: frame.height)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(isDragging ? 0.85 : 0.35), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.45), radius: isDragging ? 22 : 12, y: isDragging ? 10 : 5)
            .scaleEffect(isDragging ? 1.04 : 1)
            .position(x: frame.midX, y: frame.midY)
            .offset(dragTranslation)
            .gesture(dragGesture)
            .onTapGesture(perform: onCycleSize)
            .animation(Theme.interactive, value: placement.frame)
            .animation(Theme.interactive, value: isDragging)
            .accessibilityElement()
            .accessibilityIdentifier("pipWindow")
            .accessibilityLabel("\(placement.source.displayName) camera, picture in picture")
            .accessibilityHint("Double tap to resize. Drag to move.")
            .accessibilityAddTraits(.allowsDirectInteraction)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if !isDragging { isDragging = true }
                dragTranslation = value.translation
            }
            .onEnded { value in
                isDragging = false
                dragTranslation = .zero
                commit(translation: value.translation)
            }
    }

    /// Converts the finished drag into a clamped, normalized centre.
    ///
    /// Clamping happens here as well as in ``LayoutSolver`` so the value that
    /// gets persisted is already legal — otherwise a drag that ended off screen
    /// would be stored raw and only look right until the next resize.
    private func commit(translation: CGSize) {
        guard containerSize.width > 0, containerSize.height > 0 else { return }

        let movedCenter = CGPoint(
            x: (frame.midX + translation.width) / containerSize.width,
            y: (frame.midY + translation.height) / containerSize.height
        )
        let clamped = LayoutSolver.clampedCenter(
            movedCenter,
            windowSize: placement.frame.width,
            containerAspect: containerAspect
        )
        onMove(clamped)
    }
}
