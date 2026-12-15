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
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(color(for: row.element))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .id(row.offset)
                        }
                    }
                    .padding(12)
                }
                .frame(minHeight: 180, maxHeight: 320)
                .padding(10)
                .background(
                    Color(uiColor: .tertiarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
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
                .frame(minHeight: 44)
                .buttonStyle(.borderless)
                Spacer()
                if hasPreviousReport {
                    Button("Previous report", action: onPreviousReport)
                        .frame(minHeight: 44)
                        .buttonStyle(.borderless)
                }
            }
        }
    }

    private func color(for line: String) -> Color {
        let value = line.lowercased()
        if value.contains("error") || value.contains("failed") || value.contains("fatal") {
            return .red
        }
        if value.contains("warning") { return .orange }
        if value.contains("success") || value.contains("ready") || value.contains("completed") {
            return .green
        }
        if value.contains("compiling") || value.contains("linking") || value.contains("packaging") {
            return .accentColor
        }
        return .primary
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
        VStack(alignment: .leading, spacing: 12) {
            if isBuilding {
                ProgressView(value: progress)

                HStack(alignment: .firstTextBaseline) {
                    Text(phase.isEmpty ? "Starting build…" : phase)
                        .lineLimit(2)
                    Spacer(minLength: 12)
                    Text("\(completedSteps)/\(max(totalSteps, 1))")
                        .monospacedDigit()
                }
                .font(.footnote)
                .foregroundStyle(.secondary)

                Button("Cancel Build", role: .destructive, action: onCancel)
                    .frame(minHeight: 44)
                    .buttonStyle(.borderless)
            }

            Button(action: onBuild) {
                Text(isBuilding ? "Building IPA…" : "Build IPA")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(isDisabled)
        }
        .padding(.vertical, 4)
    }
}
