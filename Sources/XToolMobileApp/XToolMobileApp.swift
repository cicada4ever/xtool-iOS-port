import SwiftUI
import UniformTypeIdentifiers
import UIKit
import XToolMobileCore

@main
struct XToolMobileApp: App {
    var body: some Scene {
        WindowGroup {
            XToolRootView()
        }
    }
}

private struct XToolRootView: View {
    var body: some View {
        IPABuilderView()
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

private struct IPABuilderView: View {
    @State private var selectedTab: WorkspaceTab = .project
    @State private var savedProjects: [SavedMobileProject] = []
    @State private var selectedProjectID: UUID?
    @State private var pendingProjectDraft: ProjectCreationDraft?
    @State private var showingProjectCreation = false
    @State private var showingSettings = false
    @State private var showingGitHubAccount = false
    @State private var showingBuildHistory = false
    @State private var openAccountAfterSettings = false
    @AppStorage("xtool.interface.appearance") private var interfaceAppearance = "system"
    @State private var toolchain: PreparedToolchain?
    @State private var compilerEngine: MobileCompilerEngine?
    @State private var compilerEngineStatus = "Checking compiler…"
    @State private var runtimeStatus = "Checking iOS build environment…"
    @State private var isPreparingBundledRuntime = false
    @State private var attemptedRuntimeDiscovery = false
    @State private var attemptedCompilerDiscovery = false

    @State private var showingProjectImporter = false
    @State private var showingGitHubImporter = false
    @State private var manifestSetupRoute: ManifestSetupRoute?
    @State private var isPreparingManifest = false
    @State private var manifestSetupReason = ""
    @State private var isLogExpanded = false
    @State private var showingPreviousBuild = false
    @State private var isBuildingProject = false
    @State private var projectBuildProgress: MobileBuildProgress?
    @State private var latestIPA: URL?
    @State private var previousBuildLog: MobileRecoveredBuildLog?
    @State private var logLines: [String] = ["XTool is ready."]
    @State private var buildPhase = ""
    @State private var completedSteps = 0
    @State private var totalSteps = 1

    @State private var appIconAssets: MobileAppIconAssets?
    @State private var darkAppIconAssets: MobileAppIconAssets?
    @State private var tintedAppIconAssets: MobileAppIconAssets?

    @State private var appName = ""
    @State private var versionMajor = 1
    @State private var versionMinor = 0
    @State private var versionPatch = 0
    @State private var showingVersionPicker = false
    @State private var draftVersionMajor = 0
    @State private var draftVersionMinor = 0
    @State private var draftVersionPatch = 0

    @StateObject private var githubClient = IDEGitHubClient()

    private var selectedProjectRecord: SavedMobileProject? {
        savedProjects.first(where: { $0.id == selectedProjectID })
    }

    private var selectedProject: MobileProject? {
        selectedProjectRecord.map { MobileProject(root: $0.sourceRoot) }
    }

    private var hasBuildManifest: Bool {
        guard let selectedProject else { return false }
        return FileManager.default.fileExists(
            atPath: selectedProject.root.appendingPathComponent(MobileAppManifest.filename).path
        )
    }

    private var buildEnvironmentReady: Bool {
        toolchain != nil &&
        compilerEngine?.supportsClangFrontend == true &&
        compilerEngine?.supportsMachOLLD == true
    }

    private var buildEnvironmentMessage: String {
        if isPreparingBundledRuntime {
            return "Preparing the iOS SDK for on-device builds…"
        }
        if compilerEngine == nil {
            return compilerEngineStatus
        }
        if toolchain == nil {
            return runtimeStatus
        }
        if compilerEngine?.supportsClangFrontend != true {
            return "The bundled compiler is missing its Clang frontend."
        }
        if compilerEngine?.supportsMachOLLD != true {
            return "The bundled compiler is missing its iOS linker."
        }
        return "Build environment ready"
    }

    private var buildEnvironmentSymbol: String {
        if isPreparingBundledRuntime { return "arrow.triangle.2.circlepath" }
        return buildEnvironmentReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
    }

    private var progressValue: Double {
        Double(completedSteps) / Double(max(totalSteps, 1))
    }

    var body: some View {
        WorkspaceTabContainer(
            selection: $selectedTab,
            project: {
                NavigationStack {
                    ProjectLibraryHomeView(
                        projects: savedProjects,
                        onCreate: { showingProjectCreation = true },
                        onOpen: openProject,
                        onDelete: deleteProject
                    )
                    .toolbar { workspaceToolbar }
                }
            },
            appearance: {
                NavigationStack {
                    gatedWorkspace(title: "Appearance") {
                        appearanceWorkspace
                    }
                    .toolbar { workspaceToolbar }
                }
            },
            build: {
                NavigationStack {
                    gatedWorkspace(title: "Build") {
                        buildWorkspace
                    }
                    .toolbar { workspaceToolbar }
                }
            }
        )
        .preferredColorScheme(preferredColorScheme)
        .fileImporter(
            isPresented: $showingProjectImporter,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            importProjectFromFiles(result)
        }
        .sheet(isPresented: $showingProjectCreation, onDismiss: beginPendingProjectImport) {
            ProjectCreationView { draft in
                pendingProjectDraft = draft
            }
        }
        .sheet(isPresented: $showingGitHubImporter) {
            NavigationStack {
                IDEGitHubView(
                    onOpen: { url in
                        adoptGitHubProject(at: url)
                        showingGitHubImporter = false
                    },
                    client: githubClient
                )
                .navigationTitle("Choose Repository")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showingGitHubImporter = false }
                    }
                }
            }
        }
        .sheet(isPresented: $showingSettings, onDismiss: presentGitHubAccountIfNeeded) {
            NavigationStack {
                WorkspaceSettingsView(projects: savedProjects) {
                    openAccountAfterSettings = true
                    showingSettings = false
                }
            }
        }
        .sheet(isPresented: $showingGitHubAccount) {
            NavigationStack {
                IDEGitHubView(onOpen: { _ in }, client: githubClient)
                    .navigationTitle("GitHub Account")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingGitHubAccount = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showingBuildHistory) {
            if let selectedProjectRecord {
                NavigationStack {
                    BuildHistoryView(project: selectedProjectRecord)
                }
            }
        }
        .sheet(item: $manifestSetupRoute) { route in
            NavigationStack {
                MobileAppManifestSetupView(root: route.root) { manifestURL in
                    if let data = try? Data(contentsOf: manifestURL),
                       let manifest = try? JSONDecoder().decode(MobileAppManifest.self, from: data) {
                        appName = manifest.name
                    }
                    manifestSetupReason = ""
                    appendLog("Saved project configuration: \\(manifestURL.lastPathComponent)")
                    manifestSetupRoute = nil
                }
            }
        }
        .sheet(isPresented: $showingVersionPicker) {
            versionPickerSheet
        }
        .sheet(isPresented: $showingPreviousBuild) {
            NavigationStack {
                Group {
                    if let previousBuildLog {
                        ScrollView {
                            Text(previousBuildLog.preview)
                                .font(.footnote.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding()
                        }
                    } else {
                        ContentUnavailableView(
                            "No previous build log",
                            systemImage: "doc.text",
                            description: Text("A previous build report will appear here after a build.")
                        )
                    }
                }
                .navigationTitle("Previous Build")
                .toolbar {
                    ToolbarItemGroup(placement: .confirmationAction) {
                        if let previousBuildLog {
                            ShareLink(item: previousBuildLog.reportURL) {
                                Image(systemName: "square.and.arrow.up")
                            }
                            .accessibilityLabel("Share build report")
                        }
                        Button("Done") { showingPreviousBuild = false }
                    }
                }
            }
        }
        .onAppear {
            loadProjects()
            resetTransientAppearance()
            discoverCompilerEngineIfNeeded()
            discoverBundledRuntimeIfNeeded()
            recoverPreviousBuildLog()
        }
    }

    private var preferredColorScheme: ColorScheme? {
        switch interfaceAppearance {
        case "dark": .dark
        case "light": .light
        default: nil
        }
    }

    @ToolbarContentBuilder
    private var workspaceToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    showingGitHubAccount = true
                } label: {
                    Label("GitHub account", systemImage: "person.crop.circle")
                }
                Button {
                    showingSettings = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
            }
            .accessibilityLabel("Settings and account")
        }
    }

    private var appearanceWorkspace: some View {
        Form {
            Section {
                SwiftUISourcePreviewView(projectRoot: selectedProject?.root)
                    .frame(minHeight: 420)
                    .listRowInsets(EdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4))
            }

            appDetailsSection
            appIconSection
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.large)
    }

    private var buildWorkspace: some View {
        Form {
            projectAndBuildEnvironmentSection

            if !hasBuildManifest {
                Section("Project configuration") {
                    Label(
                        isPreparingManifest ? "Preparing project configuration…" : "Configuration needs attention",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.orange)

                    if !manifestSetupReason.isEmpty {
                        Text(manifestSetupReason)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        if let root = selectedProject?.root {
                            presentManifestSetup(for: root)
                        }
                    } label: {
                        Label("Review project setup", systemImage: "slider.horizontal.3")
                    }
                    .disabled(isPreparingManifest || selectedProject == nil)
                }
            }

            buildLogSection

            if latestIPA != nil {
                outputSection
            }

            if selectedProjectRecord != nil {
                Section("Build history") {
                    Button {
                        showingBuildHistory = true
                    } label: {
                        Label("View all builds and artifacts", systemImage: "clock.arrow.circlepath")
                    }
                }
            }

            Section {
                buildActionBar
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Build")
        .navigationBarTitleDisplayMode(.large)
    }

    private var projectAndBuildEnvironmentSection: some View {
        Section("Project & Build Environment") {
            if let record = selectedProjectRecord {
                HStack(spacing: 10) {
                    if let iconPath = record.primaryIconPath,
                       let image = UIImage(contentsOfFile: iconPath) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 38, height: 38)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    } else {
                        Image(systemName: "app")
                            .font(.title2)
                            .foregroundStyle(.tint)
                            .frame(width: 38, height: 38)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(record.name)
                            .font(.subheadline.weight(.semibold))
                        Text(record.source == .github ? (record.repository ?? "GitHub project") : "Files project")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if hasBuildManifest {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                Button {
                    if let root = selectedProject?.root {
                        presentManifestSetup(for: root)
                    }
                } label: {
                    Label("Project configuration", systemImage: "doc.badge.gearshape")
                        .font(.footnote)
                }
                .disabled(isPreparingManifest)
            }

            HStack(spacing: 12) {
                if isPreparingBundledRuntime {
                    ProgressView()
                } else {
                    Image(systemName: buildEnvironmentSymbol)
                        .foregroundStyle(buildEnvironmentReady ? .green : .secondary)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(buildEnvironmentReady ? "Build environment ready" : "Build environment")
                        .font(.subheadline.weight(.medium))
                    Text(buildEnvironmentMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private func gatedWorkspace<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if selectedProject == nil {
            ProjectRequiredWorkspaceView {
                selectedTab = .project
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        } else {
            content()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.large)
        }
    }

    private var appDetailsSection: some View {
        Section("Application Details") {
            HStack(spacing: 12) {
                Text("Name")
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                TextField("Application name", text: $appName)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 190)
                    .disabled(isBuildingProject)
            }

            Button(action: beginVersionSelection) {
                HStack {
                    Text("Version")
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(formattedAppVersion)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isBuildingProject)
            .accessibilityHint("Choose the major, minor, and patch version numbers.")
        }
    }

    private var appIconSection: some View {
        AppIconSectionView(
            appIconAssets: $appIconAssets,
            isBuildingProject: isBuildingProject
        )
    }

    private var outputSection: some View {
        Section("Output") {
            if let latestIPA {
                Label("IPA ready to export", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)

                Text(latestIPA.lastPathComponent)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .textSelection(.enabled)

                ShareLink(item: latestIPA) {
                    Label("Export IPA", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var buildLogSection: some View {
        Section("Build Log") {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(logLines.suffix(450).enumerated()), id: \\.offset) { index, line in
                            Text(line.isEmpty ? " " : line)
                                .font(.system(size: 11, weight: .regular, design: .monospaced))
                                .foregroundStyle(buildLogColor(for: line))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .id(index)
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
                    let last = min(logLines.count, 450) - 1
                    if last >= 0 { proxy.scrollTo(last, anchor: .bottom) }
                }
                .onChange(of: logLines.count) { _ in
                    let last = min(logLines.count, 450) - 1
                    if last >= 0 {
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo(last, anchor: .bottom)
                        }
                    }
                }
            }

            HStack {
                Button("Clear visible log") {
                    logLines.removeAll()
                }
                .font(.footnote)
                Spacer()
                if previousBuildLog != nil {
                    Button("Previous report") {
                        showingPreviousBuild = true
                    }
                    .font(.footnote)
                }
            }
        }
    }

    private func buildLogColor(for line: String) -> Color {
        let value = line.lowercased()
        if value.contains("error") || value.contains("failed") || value.contains("fatal") {
            return Color(red: 1, green: 0.34, blue: 0.36)
        }
        if value.contains("warning") {
            return Color(red: 1, green: 0.74, blue: 0.32)
        }
        if value.contains("success") || value.contains("ready") || value.contains("completed") {
            return Color(red: 0.30, green: 0.92, blue: 0.60)
        }
        if value.contains("compiling") || value.contains("linking") || value.contains("packaging") {
            return Color(red: 0.37, green: 0.73, blue: 1)
        }
        return Color(red: 0.84, green: 0.87, blue: 0.91)
    }

    private var buildActionBar: some View {
        VStack(spacing: 10) {
            if isBuildingProject {
                VStack(spacing: 8) {
                    ProgressView(value: progressValue)
                    HStack {
                        Text(buildPhase.isEmpty ? "Starting build…" : buildPhase)
                            .lineLimit(2)
                        Spacer()
                        Text("\\(completedSteps)/\\(max(totalSteps, 1))")
                            .monospacedDigit()
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                    Button("Cancel build", role: .destructive) {
                        projectBuildProgress?.cancel()
                        appendLog("Cancellation requested. Waiting for the current native compiler step to finish.")
                    }
                    .font(.footnote)
                }
            }

            Button(action: buildProjectIPA) {
                Label(isBuildingProject ? "Building IPA…" : "Build IPA", systemImage: "hammer.fill")
                    .frame(maxWidth: .infinity)
            }
            .modifier(ProminentGlassButtonModifier())
            .controlSize(.large)
            .disabled(isBuildingProject || isPreparingManifest || !hasBuildManifest)
        }
        .padding(.vertical, 8)
    }

    private var formattedAppVersion: String {
        "V\(versionMajor).\(versionMinor).\(versionPatch)"
    }

    private func beginVersionSelection() {
        draftVersionMajor = versionMajor
        draftVersionMinor = versionMinor
        draftVersionPatch = versionPatch
        showingVersionPicker = true
    }

    private var versionPickerSheet: some View {
        NavigationStack {
            HStack(spacing: 0) {
                versionWheel("Major", selection: $draftVersionMajor)
                versionWheel("Minor", selection: $draftVersionMinor)
                versionWheel("Patch", selection: $draftVersionPatch)
            }
            .padding(.horizontal, 6)
            .navigationTitle("Version")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        showingVersionPicker = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        versionMajor = draftVersionMajor
                        versionMinor = draftVersionMinor
                        versionPatch = draftVersionPatch
                        showingVersionPicker = false
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel("Confirm version")
                }
            }
        }
        .presentationDetents([.height(340)])
    }

    private func versionWheel(_ title: String, selection: Binding<Int>) -> some View {
        VStack(spacing: 0) {
            Text(title.uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Picker(title, selection: selection) {
                ForEach(0...100, id: \.self) { value in
                    Text("\(value)").tag(value)
                }
            }
            .labelsHidden()
            .pickerStyle(.wheel)
            .frame(maxWidth: .infinity)
            .clipped()
        }
        .frame(maxWidth: .infinity)
    }

    private func loadProjects() {
        do {
            savedProjects = try MobileProjectLibraryStore.load()
            // The launch screen is the library. A project is activated only when the
            // user opens it, and version/unsaved editor values start clean each launch.
            selectedProjectID = nil
        } catch {
            appendLog("Could not load project library: \\(error.localizedDescription)")
        }
    }

    private func resetTransientAppearance() {
        appName = ""
        versionMajor = 1
        versionMinor = 0
        versionPatch = 0
        appIconAssets = nil
        darkAppIconAssets = nil
        tintedAppIconAssets = nil
        latestIPA = nil
        logLines = ["XTool is ready."]
    }

    private func beginPendingProjectImport() {
        guard let draft = pendingProjectDraft else { return }
        if draft.source == .github {
            showingGitHubImporter = true
        } else {
            showingProjectImporter = true
        }
    }

    private func importProjectFromFiles(_ result: Result<[URL], Error>) {
        guard !isBuildingProject, let draft = pendingProjectDraft else { return }
        do {
            guard let url = try result.get().first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let record = try MobileProjectLibraryStore.create(from: url, draft: draft)
            registerProject(record)
            pendingProjectDraft = nil
        } catch {
            appendLog("Could not import project from Files: \\(error.localizedDescription)")
            manifestSetupReason = error.localizedDescription
        }
    }

    private func adoptGitHubProject(at url: URL) {
        guard let draft = pendingProjectDraft else {
            appendLog("Choose New Project before importing a GitHub repository.")
            return
        }
        do {
            let checkout = IDEGitHubClient.checkout(in: url)
            let record = try MobileProjectLibraryStore.create(
                from: url,
                draft: draft,
                repository: checkout?.repository,
                branch: checkout?.branch,
                adoptManagedImport: true
            )
            registerProject(record)
            pendingProjectDraft = nil
        } catch {
            appendLog("Could not add GitHub project to the library: \\(error.localizedDescription)")
        }
    }

    private func registerProject(_ record: SavedMobileProject) {
        savedProjects.removeAll { $0.id == record.id }
        savedProjects.insert(record, at: 0)
        do {
            try MobileProjectLibraryStore.save(savedProjects)
        } catch {
            appendLog("Project was imported but its library record could not be saved: \\(error.localizedDescription)")
        }
        openProject(record)
    }

    private func openProject(_ record: SavedMobileProject) {
        guard !isBuildingProject else { return }
        selectedProjectID = record.id
        appName = record.name
        versionMajor = 1
        versionMinor = 0
        versionPatch = 0
        latestIPA = nil
        logLines = ["Opened project: \\(record.name)"]
        manifestSetupReason = ""
        selectedTab = .appearance

        var updated = record
        updated.lastOpenedAt = Date()
        do {
            try MobileProjectLibraryStore.update(updated, in: &savedProjects)
        } catch {
            appendLog("Could not update project usage: \\(error.localizedDescription)")
        }

        if let iconPath = record.primaryIconPath,
           let data = try? Data(contentsOf: URL(fileURLWithPath: iconPath)) {
            let assetsDirectory = record.containerURL
                .appendingPathComponent("Project Assets", isDirectory: true)
                .appendingPathComponent("Primary", isDirectory: true)
            if let prepared = try? AppIconSelection.prepare(data: data, in: assetsDirectory) {
                appIconAssets = prepared.assets
            }
        }

        if hasBuildManifest {
            appendLog("XTool project configuration found.")
        } else {
            prepareProjectManifest(in: record.sourceRoot)
        }
        recoverPreviousBuildLog()
    }

    private func deleteProject(_ record: SavedMobileProject) {
        do {
            try MobileProjectLibraryStore.remove(record, from: &savedProjects)
            if selectedProjectID == record.id {
                selectedProjectID = nil
                resetTransientAppearance()
            }
        } catch {
            appendLog("Could not delete project: \\(error.localizedDescription)")
        }
    }

    private func presentGitHubAccountIfNeeded() {
        guard openAccountAfterSettings else { return }
        openAccountAfterSettings = false
        showingGitHubAccount = true
    }

    private func prepareProjectManifest(in root: URL) {
        isPreparingManifest = true
        manifestSetupReason = ""

        Task {
            do {
                let generatedURL = try await Task.detached(priority: .utility) {
                    try MobileAppManifestGenerator.createIfMissing(in: root)
                }.value

                if let generatedURL {
                    manifestSetupReason =
                        "Generated automatically. The default bundle identifier uses com.example; " +
                        "replace it before distribution."
                    if FileManager.default.fileExists(
                        atPath: root.appendingPathComponent("Package.swift").path
                    ) {
                        manifestSetupReason +=
                            " Package.swift was detected; external SwiftPM dependencies " +
                            "still need host preparation."
                    }
                    appendLog("Generated \(generatedURL.lastPathComponent) automatically.")
                    if appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       let data = try? Data(contentsOf: generatedURL),
                       let manifest = try? JSONDecoder().decode(MobileAppManifest.self, from: data) {
                        appName = manifest.name
                    }
                } else {
                    manifestSetupReason = ""
                    appendLog("The project already has an XTool mobile configuration.")
                }
            } catch {
                manifestSetupReason = error.localizedDescription
                appendLog("Automatic project configuration needs input: \(error.localizedDescription)")
            }
            isPreparingManifest = false
        }
    }

    private func presentManifestSetup(for root: URL) {
        manifestSetupRoute = ManifestSetupRoute(root: root)
    }

    private func buildProjectIPA() {
        guard !isBuildingProject else { return }
        guard let project = selectedProject else {
            appendLog("Choose and import a project before building.")
            return
        }
        guard hasBuildManifest else {
            appendLog("Build stopped: this project needs xtool-mobile.json. Prepare the project on a compatible build host first.")
            isLogExpanded = true
            return
        }
        guard let toolchain else {
            appendLog("Build stopped: the bundled iOS SDK/runtime is not ready. \(runtimeStatus)")
            isLogExpanded = true
            return
        }
        guard let engine = compilerEngine else {
            appendLog("Build stopped: the compiler engine is unavailable. \(compilerEngineStatus)")
            isLogExpanded = true
            return
        }
        guard engine.supportsClangFrontend, engine.supportsMachOLLD else {
            appendLog("Build stopped: the bundled compiler is missing its Clang frontend or Mach-O linker.")
            isLogExpanded = true
            return
        }

        do {
            _ = try MobileAppManifest.load(from: project.root)
            let selectedAppName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !selectedAppName.isEmpty else {
                appendLog("Enter an app name before building.")
                return
            }
            let selectedAppVersion = "\(versionMajor).\(versionMinor).\(versionPatch)"
            let documents = try FileManager.default.url(
                for: .documentDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            let output = documents.appendingPathComponent("Builds", isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let progress = MobileBuildProgress()
            let selectedAppIcon = appIconAssets
            projectBuildProgress = progress
            latestIPA = nil
            buildPhase = "Preparing build"
            completedSteps = 0
            totalSteps = 1
            isBuildingProject = true
            appendLog("Building \(project.name)…")

            Task {
                let worker = Task.detached(priority: .userInitiated) {
                    defer { progress.finish() }
                    return try MobileProjectBuilder.build(
                        project: project,
                        toolchain: toolchain,
                        engine: engine,
                        outputDirectory: output,
                        log: { progress.append($0) },
                        isCancelled: { progress.isCancelled },
                        appIcon: selectedAppIcon,
                        appName: selectedAppName,
                        appVersion: selectedAppVersion
                    )
                }

                while !progress.isFinished {
                    for line in progress.drain() { appendLog(line) }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
                for line in progress.drain() { appendLog(line) }

                do {
                    let result = try await worker.value
                    latestIPA = result.ipaURL
                    appendLog("IPA ready to export: \(result.ipaURL.lastPathComponent)")
                } catch is CancellationError {
                    appendLog("Build cancelled.")
                } catch {
                    appendLog("Build failed: \(error)")
                }

                isBuildingProject = false
                projectBuildProgress = nil
                recoverPreviousBuildLog()
            }
        } catch {
            appendLog("Cannot start build: \(error)")
            isLogExpanded = true
        }
    }

    private func discoverCompilerEngineIfNeeded() {
        guard !attemptedCompilerDiscovery else { return }
        attemptedCompilerDiscovery = true

        do {
            let engine = try MobileCompilerEngine.loadFromApplicationBundle()
            compilerEngine = engine
            compilerEngineStatus = "Embedded compiler loaded (\(engine.version))."
            appendLog("Compiler engine ready.")
        } catch {
            compilerEngine = nil
            compilerEngineStatus = "Compiler engine unavailable: \(error.localizedDescription)"
            appendLog("Compiler engine could not be loaded: \(error)")
        }
    }

    private func discoverBundledRuntimeIfNeeded() {
        guard !attemptedRuntimeDiscovery else { return }
        attemptedRuntimeDiscovery = true

        guard let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            runtimeStatus = "Application Support is unavailable."
            appendLog(runtimeStatus)
            return
        }

        let extractedRoot = applicationSupport.appendingPathComponent(
            "XToolMobileRuntime",
            isDirectory: true
        )

        let existing = PreparedToolchain(root: extractedRoot)
        if (try? existing.validate()) != nil {
            toolchain = existing
            runtimeStatus = "Bundled iOS SDK is ready."
            appendLog(runtimeStatus)
            return
        }

        guard let archiveURL = Bundle.main.url(forResource: "MobileRuntime", withExtension: "tar") else {
            runtimeStatus = "The bundled iOS SDK archive is missing from this app build."
            appendLog(runtimeStatus)
            return
        }

        isPreparingBundledRuntime = true
        runtimeStatus = "Preparing the bundled iOS SDK…"
        appendLog(runtimeStatus)

        Task {
            do {
                let selected = try await Task.detached(priority: .userInitiated) {
                    let fileManager = FileManager.default
                    try fileManager.createDirectory(
                        at: applicationSupport,
                        withIntermediateDirectories: true
                    )

                    if fileManager.fileExists(atPath: extractedRoot.path) {
                        try fileManager.removeItem(at: extractedRoot)
                    }

                    try MobileRuntimeArchive.extractTar(at: archiveURL, to: applicationSupport)

                    let selected = PreparedToolchain(root: extractedRoot)
                    try selected.validate()
                    return selected
                }.value

                toolchain = selected
                runtimeStatus = "Bundled iOS SDK is ready."
                appendLog(runtimeStatus)
            } catch {
                runtimeStatus = "Could not prepare the bundled iOS SDK: \(String(describing: error))"
                appendLog(runtimeStatus)
            }
            isPreparingBundledRuntime = false
        }
    }

    private func recoverPreviousBuildLog() {
        guard let documents = FileManager.default.urls(
            for: .documentDirectory,
            in: .userDomainMask
        ).first else { return }

        let builds = documents.appendingPathComponent("Builds")
        Task {
            do {
                let recovered = try await Task.detached(priority: .utility) {
                    try MobileBuildLogRecovery.latest(in: builds)
                }.value
                previousBuildLog = recovered
            } catch {
                appendLog("Could not recover the previous build log: \(error)")
            }
        }
    }

    private func appendLog(_ line: String) {
        logLines.append(line)
        while logLines.count > 500 ||
              (logLines.count > 1 && logLines.reduce(0, { $0 + $1.utf8.count }) > 2_000_000) {
            logLines.removeFirst()
        }

        if line.hasPrefix("Compiling ") ||
           line.hasPrefix("Linking ") ||
           line == "Packaging unsigned IPA" {
            buildPhase = line
        }

        if line.hasPrefix("Build progress:"), let value = line.split(separator: " ").last {
            let parts = value.split(separator: "/")
            if parts.count == 2,
               let done = Int(parts[0]),
               let total = Int(parts[1]) {
                completedSteps = done
                totalSteps = max(total, 1)
            }
        }
    }
}
