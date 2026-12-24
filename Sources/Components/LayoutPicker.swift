import SwiftUI

/// Switches between the three arrangements.
///
/// Every layout is one tap away rather than being cycled through, because
/// switching is instantaneous and users pick a layout for a shot, not by
/// stepping through options.
struct LayoutPicker: View {

    var selection: VideoLayout
    var onSelect: (VideoLayout) -> Void

    @Namespace private var highlight

    var body: some View {
        HStack(spacing: 2) {
            ForEach(VideoLayout.allCases) { layout in
                button(for: layout)
            }
        }
        .padding(3)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("layoutPicker")
    }

    private func button(for layout: VideoLayout) -> some View {
        let isSelected = layout == selection

        return Button {
            onSelect(layout)
        } label: {
            Group {
                if layout == .solo {
                    Text("Solo").font(.system(size: 12, weight: .bold))
                } else {
                    Image(systemName: layout.symbolName)
                }
            }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isSelected ? Color.black : Theme.onVideoSecondary)
                .frame(width: 36, height: 42)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(Color.accentColor)
                            .matchedGeometryEffect(id: "layoutHighlight", in: highlight)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(Theme.interactive, value: selection)
        .accessibilityLabel(layout.displayName)
        .accessibilityIdentifier("layout.\(layout.rawValue)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Picks the rear lens, in the style of Apple's Camera zoom control.
///
/// Only lenses this device can genuinely run *alongside the front camera* appear
/// here — that set is narrower than "lenses the phone has", and is resolved at
/// runtime by ``MultiCamDeviceSetResolver``.
struct LensPicker: View {

    var options: [LensOption]
    var selection: CameraLens
    var onSelect: (CameraLens) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options) { option in
                button(for: option)
            }
        }
        .padding(4)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lensPicker")
    }

    private func button(for option: LensOption) -> some View {
        let isSelected = option.lens == selection

        return Button {
            onSelect(option.lens)
        } label: {
            Text(option.shortLabel)
                .font(.system(size: isSelected ? 14 : 12, weight: .semibold, design: .rounded))
                .foregroundStyle(isSelected ? Color.yellow : Theme.onVideo)
                .frame(width: 36, height: 36)
                .background {
                    Circle().fill(Color.black.opacity(isSelected ? 0.45 : 0.22))
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .animation(Theme.interactive, value: selection)
        .accessibilityLabel(option.lens.displayName)
        .accessibilityIdentifier("lens.\(option.lens.rawValue)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

#Preview {
    VStack(spacing: 24) {
        LayoutPicker(selection: .rearFullscreen) { _ in }
        LensPicker(
            options: [
                LensOption(lens: .ultraWide, shortLabel: "0.5×"),
                LensOption(lens: .wide, shortLabel: "1×"),
                LensOption(lens: .telephoto, shortLabel: "5×"),
            ],
            selection: .wide
        ) { _ in }
    }
    .padding(40)
    .background(Color.black)
}
