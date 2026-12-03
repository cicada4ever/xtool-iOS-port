import SwiftUI

struct BuildLogSection: View {
    @Binding var lines: [String]
    let hasPreviousReport: Bool
    let onPreviousReport: () -> Void

    var body: some View {
        Section("Build Log") {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(lines.suffix(450).enumerated()), id: \.offset) { row in
                            Text(row.element.isEmpty ? " " : row.element)
                                .font(.system(size: 11, weight: .regular, design: .monospaced))
                                .foregroundStyle(color(for: row.element))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .id(row.offset)
                        }
                    }
                    .padding(12)
                }
                .frame(height: 330)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .stroke(Color.white.opacity(0.10), lineWidth: 0.7)
                }
                .onAppear {
                    let last = min(lines.count, 450) - 1
                    if last >= 0 { proxy.scrollTo(last, anchor: .bottom) }
                }
                .onChange(of: lines.last) { _ in
                    let last = min(lines.count, 450) - 1
                    if last >= 0 {
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo(last, anchor: .bottom)
                        }
                    }
                }
            }

            HStack {
                Button("Clear visible log") {
                    lines.removeAll()
                }
                .font(.footnote)
                Spacer()
                if hasPreviousReport {
                    Button("Previous report", action: onPreviousReport)
                        .font(.footnote)
                }
            }
        }
    }

    private func color(for line: String) -> Color {
        let value = line.lowercased()
        if value.contains("error") || value.contains("failed") || value.contains("fatal") {
            return Color(red: 1, green: 0.34, blue: 0.36)
        }
        if value.contains("warning") { return Color(red: 1, green: 0.74, blue: 0.32) }
        if value.contains("success") || value.contains("ready") || value.contains("completed") {
            return Color(red: 0.30, green: 0.92, blue: 0.60)
        }
        if value.contains("compiling") || value.contains("linking") || value.contains("packaging") {
            return Color(red: 0.37, green: 0.73, blue: 1)
        }
        return Color(red: 0.84, green: 0.87, blue: 0.91)
    }
}

struct BuildActionSection: View {
    let isBuilding: Bool
    let progress: Double
    let phase: String
    let completedSteps: Int
    let totalSteps: Int
    let isDisabled: Bool
    let onCancel: () -> Void
    let onBuild: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            if isBuilding {
                VStack(spacing: 8) {
                    ProgressView(value: progress)
                    HStack {
                        Text(phase.isEmpty ? "Starting build…" : phase)
                            .lineLimit(2)
                        Spacer()
                        Text("\\(completedSteps)/\\(max(totalSteps, 1))")
                            .monospacedDigit()
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                    Button("Cancel build", role: .destructive, action: onCancel)
                        .font(.footnote)
                }
            }

            Button(action: onBuild) {
                Label(isBuilding ? "Building IPA…" : "Build IPA", systemImage: "hammer.fill")
                    .frame(maxWidth: .infinity)
            }
            .modifier(ProminentGlassButtonModifier())
            .controlSize(.large)
            .disabled(isDisabled)
        }
        .padding(.vertical, 8)
    }
}

private struct ProminentGlassButtonModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glassProminent)
        } else {
            content.buttonStyle(.borderedProminent)
        }
    }
}
