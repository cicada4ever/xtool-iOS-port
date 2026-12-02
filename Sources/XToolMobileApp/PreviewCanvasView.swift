import SwiftUI
import UIKit

private struct PreviewGlassButtonModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

/// A separate workspace for inspecting an application's SwiftUI interface.
/// It deliberately does not call the IPA build pipeline.
struct PreviewCanvasView: View {
    let onContinue: () -> Void

    @State private var appearance = PreviewCanvasAppearance.system
    @State private var orientation = PreviewCanvasOrientation.portrait
    @State private var isShowingFullScreen = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Preview")
                        .font(.headline)
                    Text("STEP 3 OF 4")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                PreviewCanvasControls(
                    appearance: $appearance,
                    orientation: $orientation,
                    showsFullScreenButton: true,
                    onFullScreen: { isShowingFullScreen = true }
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)

            Divider()

            PreviewCanvasViewport(
                appearance: appearance,
                orientation: orientation
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Button(action: onContinue) {
                Label("Continue to Build", systemImage: "arrow.right")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .background(Color(uiColor: .systemBackground))
        .animation(.easeInOut(duration: 0.2), value: appearance)
        .animation(.easeInOut(duration: 0.2), value: orientation)
        .fullScreenCover(isPresented: $isShowingFullScreen) {
            PreviewCanvasFullScreenView(
                appearance: $appearance,
                orientation: $orientation
            )
        }
    }
}

private enum PreviewCanvasAppearance: CaseIterable {
    case system
    case light
    case dark

    var symbolName: String {
        switch self {
        case .system:
            "circle.lefthalf.filled"
        case .light:
            "sun.max"
        case .dark:
            "moon"
        }
    }

    var title: String {
        switch self {
        case .system:
            "System"
        case .light:
            "Light"
        case .dark:
            "Dark"
        }
    }

    var next: Self {
        let allCases = Self.allCases
        guard let index = allCases.firstIndex(of: self) else { return .system }
        return allCases[(index + 1) % allCases.count]
    }
}

private enum PreviewCanvasOrientation {
    case portrait
    case landscape

    var symbolName: String {
        switch self {
        case .portrait:
            "rectangle.portrait"
        case .landscape:
            "rectangle.landscape"
        }
    }

    var title: String {
        switch self {
        case .portrait:
            "Portrait"
        case .landscape:
            "Landscape"
        }
    }

    var aspectRatio: CGFloat {
        switch self {
        case .portrait:
            0.46
        case .landscape:
            2.17
        }
    }
}

private struct PreviewCanvasControls: View {
    @Binding var appearance: PreviewCanvasAppearance
    @Binding var orientation: PreviewCanvasOrientation

    var showsFullScreenButton: Bool
    var onFullScreen: (() -> Void)?

    var body: some View {
        HStack(spacing: 7) {
            Button {
                appearance = appearance.next
            } label: {
                Image(systemName: appearance.symbolName)
                    .frame(width: 31, height: 31)
            }
            .modifier(PreviewGlassButtonModifier())
            .controlSize(.small)
            .accessibilityLabel("Preview appearance: \(appearance.title)")
            .accessibilityHint("Cycles between System, Light, and Dark.")

            HStack(spacing: 4) {
                orientationButton(.portrait)
                orientationButton(.landscape)
            }

            if showsFullScreenButton {
                Button {
                    onFullScreen?()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .frame(width: 31, height: 31)
                }
                .modifier(PreviewGlassButtonModifier())
                .controlSize(.small)
                .accessibilityLabel("Show preview full screen")
            }
        }
    }

    private func orientationButton(_ selection: PreviewCanvasOrientation) -> some View {
        Button {
            orientation = selection
        } label: {
            Image(systemName: selection.symbolName)
                .frame(width: 31, height: 31)
        }
        .modifier(PreviewGlassButtonModifier())
        .controlSize(.small)
        .tint(orientation == selection ? Color.accentColor : Color.secondary)
        .accessibilityLabel("\(selection.title) preview")
        .accessibilityAddTraits(orientation == selection ? .isSelected : [])
    }
}

private struct PreviewCanvasViewport: View {
    let appearance: PreviewCanvasAppearance
    let orientation: PreviewCanvasOrientation

    var body: some View {
        GeometryReader { geometry in
            let size = fittedCanvasSize(in: geometry.size)

            ZStack {
                Color(uiColor: .secondarySystemBackground)

                canvasSurface
                    .frame(width: size.width, height: size.height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(16)
            }
        }
    }

    @ViewBuilder
    private var canvasSurface: some View {
        switch appearance {
        case .system:
            canvasCard
        case .light:
            canvasCard.environment(\.colorScheme, .light)
        case .dark:
            canvasCard.environment(\.colorScheme, .dark)
        }
    }

    private var canvasCard: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .fill(Color(uiColor: .systemBackground))
            .overlay {
                VStack(spacing: 11) {
                    Image(systemName: "rectangle.dashed")
                        .font(.system(size: 30, weight: .regular))
                        .foregroundStyle(.tertiary)

                    Text("Preview runtime not connected")
                        .font(.headline)
                        .multilineTextAlignment(.center)

                    Text(
                        "iOS must execute compiled Swift code to render a native SwiftUI " +
                        "screen. LiveContainer can host an already-built app or compiled " +
                        "payload, but it cannot interpret project source files."
                    )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 310)

                    Text(
                        "A preview-only mode can compile changed code incrementally without " +
                        "packaging or signing a full IPA."
                    )
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
                .padding(24)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(Color(uiColor: .separator), lineWidth: 1)
            }
    }

    private func fittedCanvasSize(in availableSize: CGSize) -> CGSize {
        let availableWidth = max(0, availableSize.width - 32)
        let availableHeight = max(0, availableSize.height - 32)
        let width = min(availableWidth, availableHeight * orientation.aspectRatio)
        let height = width / orientation.aspectRatio
        return CGSize(width: width, height: height)
    }
}

private struct PreviewCanvasFullScreenView: View {
    @Environment(\.dismiss) private var dismiss

    @Binding var appearance: PreviewCanvasAppearance
    @Binding var orientation: PreviewCanvasOrientation

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .frame(width: 31, height: 31)
                }
                .modifier(PreviewGlassButtonModifier())
                .controlSize(.small)
                .accessibilityLabel("Close full-screen preview")

                Spacer(minLength: 8)

                PreviewCanvasControls(
                    appearance: $appearance,
                    orientation: $orientation,
                    showsFullScreenButton: false,
                    onFullScreen: nil
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)

            Divider()

            PreviewCanvasViewport(
                appearance: appearance,
                orientation: orientation
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(uiColor: .systemBackground))
    }
}
