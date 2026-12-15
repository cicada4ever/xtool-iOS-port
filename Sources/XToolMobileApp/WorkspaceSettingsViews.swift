import SwiftUI
import UIKit

struct WorkspaceSettingsView: View {
    let projects: [SavedMobileProject]
    let isBusy: Bool
    let onDeleteAllData: () throws -> Void
    @Environment(\.dismiss) private var dismiss
    let onOpenGitHubAccount: () -> Void

    @AppStorage("xtool.interface.appearance") private var appearance = "system"
    @AppStorage("xtool.project.layout") private var projectLayout = "grid"
    @State private var storageBytes: Int64 = 0
    @State private var isMeasuringStorage = true
    @State private var isPerformingStorageAction = false
    @State private var showingCacheCleared = false
    @State private var showingBuildCleanupConfirmation = false
    @State private var showingAllDataCleanupConfirmation = false
    @State private var showingBuildsCleared = false
    @State private var showingAllDataDeleted = false
    @State private var storageError = ""

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Interface", selection: $appearance) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
            }

            Section("Projects") {
                Picker("Default layout", selection: $projectLayout) {
                    Text("Grid").tag("grid")
                    Text("List").tag("list")
                }
                .pickerStyle(.segmented)
                LabeledContent("Saved projects") {
                    Text("\(projects.count)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            Section("Storage") {
                LabeledContent("App data on this device") {
                    if isMeasuringStorage {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(ByteCountFormatter.string(fromByteCount: storageBytes, countStyle: .file))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                Button {
                    clearCaches()
                } label: {
                    Label("Clear compiler caches", systemImage: "trash").frame(minHeight: 44)
                }
                .disabled(isBusy || isPerformingStorageAction || isMeasuringStorage)

                Button(role: .destructive) {
                    showingBuildCleanupConfirmation = true
                } label: {
                    Label("Delete all saved builds", systemImage: "trash.slash").frame(minHeight: 44)
                }
                .disabled(isBusy || isPerformingStorageAction || isMeasuringStorage)

                Text(
                    "The total includes project documents, app support files such as the downloaded SDK/runtime, " +
                    "caches, preferences and temporary files. Clearing compiler caches keeps your source, saved builds " +
                    "and SDK/runtime. Deleting saved builds removes build folders, logs, notes and exported IPA files."
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button(role: .destructive) {
                    showingAllDataCleanupConfirmation = true
                } label: {
                    Label("Delete all documents & data", systemImage: "trash").frame(minHeight: 44)
                }
                .disabled(isBusy || isPerformingStorageAction || isMeasuringStorage)

                Text(
                    "This permanently removes all saved projects and source files, build outputs, the downloaded SDK/runtime, " +
                    "caches, preferences, temporary files and the saved GitHub sign-in token. XTool itself remains installed."
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if showingCacheCleared {
                    Label("Compiler caches cleared.", systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(.green)
                }
                if showingBuildsCleared {
                    Label("Saved build folders cleared.", systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(.green)
                }
                if showingAllDataDeleted {
                    Label("All local documents and data were deleted.", systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(.green)
                }
                if !storageError.isEmpty {
                    Text(storageError).font(.footnote).foregroundStyle(.orange).textSelection(.enabled)
                }
            }

            Section("Account") {
                Button(action: onOpenGitHubAccount) {
                    Label("GitHub account", systemImage: "chevron.left.forwardslash.chevron.right")
                        .frame(minHeight: 44)
                }
                Text("Connect a GitHub account to browse private repositories and refresh saved projects.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("About") {
                HStack(spacing: 12) {
                    Image(systemName: "hammer.circle.fill")
                        .font(.system(size: 42))
                        .foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("XTool Mobile")
                            .font(.headline)
                        Text("Native Swift project workspace")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Version") {
                    Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Development")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Build") {
                    Text(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Bundle ID") {
                    Text(Bundle.main.bundleIdentifier ?? "Unavailable")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Text(
                    "Keep this identifier the same in every update IPA. A different bundle ID is a different app identity and uses separate app storage."
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let repositoryURL = URL(string: "https://github.com/cicada4ever/xtool-iOS-port") {
                    Link(destination: repositoryURL) {
                        Label("GitHub repository", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                }
                if let upstreamURL = URL(string: "https://github.com/xtool-org/xtool") {
                    Link(destination: upstreamURL) {
                        Label("Original XTool project", systemImage: "arrow.up.right.square")
                    }
                }
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .confirmationDialog(
            "Delete all saved build folders?",
            isPresented: $showingBuildCleanupConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete all builds", role: .destructive) {
                clearBuildHistory()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(
                "This removes every build log, build note and exported artifact from all saved projects. " +
                "Project source folders and settings are kept."
            )
        }
        .confirmationDialog(
            "Delete all documents and app data?",
            isPresented: $showingAllDataCleanupConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete all data", role: .destructive) { deleteAllLocalData() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(
                "This cannot be undone. It removes every saved project and source file, build and artifact, " +
                "the downloaded SDK/runtime, caches, preferences, temporary files and the saved GitHub token."
            )
        }
        .task { await refreshStorageUsage() }
    }

    private func refreshStorageUsage() async {
        isMeasuringStorage = true
        defer { isMeasuringStorage = false }
        do {
            storageBytes = try await Task.detached(priority: .utility) {
                try MobileProjectLibraryStore.storageBytes()
            }.value
            storageError = ""
        } catch {
            storageError = "Could not measure app storage: \(error.localizedDescription)"
        }
    }

    private func clearBuildHistory() {
        guard !isBusy, !isPerformingStorageAction else { return }
        isPerformingStorageAction = true
        Task {
            do {
                try await Task.detached(priority: .utility) {
                    try MobileProjectLibraryStore.clearBuildHistory(for: projects)
                }.value
                showingBuildsCleared = true
                storageError = ""
            } catch {
                storageError = error.localizedDescription
            }
            isPerformingStorageAction = false
            await refreshStorageUsage()
        }
    }

    private func clearCaches() {
        guard !isBusy, !isPerformingStorageAction else { return }
        isPerformingStorageAction = true
        Task {
            do {
                try await Task.detached(priority: .utility) {
                    try MobileProjectLibraryStore.clearCompilerCaches(for: projects)
                }.value
                showingCacheCleared = true
                storageError = ""
            } catch {
                storageError = error.localizedDescription
            }
            isPerformingStorageAction = false
            await refreshStorageUsage()
        }
    }

    private func deleteAllLocalData() {
        guard !isBusy, !isPerformingStorageAction else { return }
        isPerformingStorageAction = true
        showingAllDataDeleted = false
        Task {
            do {
                try await Task.detached(priority: .utility) {
                    try MobileProjectLibraryStore.deleteAllLocalData()
                }.value
                try onDeleteAllData()
                showingAllDataDeleted = true
                storageError = ""
            } catch {
                storageError = error.localizedDescription
            }
            isPerformingStorageAction = false
            await refreshStorageUsage()
        }
    }
}

struct BuildHistoryView: View {
    let project: SavedMobileProject
    @Environment(\.dismiss) private var dismiss

    private var builds: [URL] {
        MobileProjectLibraryStore.buildFolders(for: project)
    }

    var body: some View {
        List {
            if builds.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "hammer")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("No builds yet")
                        .font(.headline)
                    Text("Each build will be saved here with its logs and artifacts.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                ForEach(builds, id: \.path) { folder in
                    NavigationLink {
                        BuildRunDetailView(folder: folder)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "shippingbox")
                                .font(.title3)
                                .foregroundStyle(.tint)
                                .frame(width: 38, height: 38)
                                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(folder.lastPathComponent)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(buildSummary(folder))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(minHeight: 56)
                    }
                }
            }
        }
        .navigationTitle("Builds")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }

    private func buildSummary(_ folder: URL) -> String {
        let log = folder.appendingPathComponent("build.log")
        let data = try? Data(contentsOf: log)
        let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        if text.contains("SUCCESS:") { return "Completed · \(artifactCount(folder)) artifact(s)" }
        if text.contains("BUILD FAILED:") { return "Failed · Logs available" }
        return "Interrupted or in progress · Logs available"
    }

    private func artifactCount(_ folder: URL) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { ["ipa", "zip", "png", "txt"].contains($0.pathExtension.lowercased()) }.count
    }
}

struct BuildRunDetailView: View {
    let folder: URL

    @State private var logText = ""
    @State private var note = ""
    @State private var artifacts: [URL] = []
    @State private var copied = false
    @State private var noteSaveError = ""

    private let fileManager = FileManager.default

    var body: some View {
        Form {
            Section("Build Log") {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(Array(logText.split(
                                separator: "\n",
                                omittingEmptySubsequences: false
                            ).enumerated()), id: \.offset) { row in
                                Text(row.element.isEmpty ? " " : String(row.element))
                                    .font(.system(.footnote, design: .monospaced))
                                    .foregroundStyle(logColor(String(row.element)))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                                    .id(row.offset)
                            }
                        }
                        .padding(10)
                    }
                    .frame(minHeight: 150, maxHeight: 300)
                    .background(
                        Color(uiColor: .tertiarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .onChange(of: logText) { newValue in
                        let count = newValue.split(
                            separator: "\n",
                            omittingEmptySubsequences: false
                        ).count
                        guard count > 0 else { return }
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo(count - 1, anchor: .bottom)
                        }
                    }
                }

                Button {
                    UIPasteboard.general.string = logText
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy Build Log",
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .frame(minHeight: 44)
                .buttonStyle(.borderless)
            }

            Section("Build Note") {
                TextEditor(text: $note)
                    .frame(minHeight: 100)

                Button("Save Note") {
                    saveNote()
                }
                .frame(minHeight: 44)
                .buttonStyle(.borderless)

                if !noteSaveError.isEmpty {
                    Text(noteSaveError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }

            Section("Artifacts") {
                if artifacts.isEmpty {
                    Text("No exported artifacts in this build folder.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(artifacts, id: \.path) { artifact in
                        ShareLink(item: artifact) {
                            Label(artifact.lastPathComponent, systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
        }
        .navigationTitle(folder.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadBuild()
        }
    }

    private func loadBuild() async {
        let logURL = folder.appendingPathComponent("build.log")
        let noteURL = folder.appendingPathComponent("build-notes.txt")
        let files = (try? fileManager.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil
        )) ?? []

        logText = (try? String(contentsOf: logURL, encoding: .utf8)) ?? "No build log was saved."
        note = (try? String(contentsOf: noteURL, encoding: .utf8)) ?? ""
        artifacts = files.filter { file in
            let extensionName = file.pathExtension.lowercased()
            let isBuildArtifact = ["ipa", "zip", "png", "txt"].contains(extensionName)
            let isLogOrNote = ["build.log", "build-notes.txt"].contains(file.lastPathComponent)
            return isBuildArtifact && !isLogOrNote
        }
    }

    private func saveNote() {
        do {
            try note.write(
                to: folder.appendingPathComponent("build-notes.txt"),
                atomically: true,
                encoding: .utf8
            )
            noteSaveError = ""
        } catch {
            noteSaveError = "Could not save the build note: \(error.localizedDescription)"
        }
    }

    private func logColor(_ line: String) -> Color {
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
