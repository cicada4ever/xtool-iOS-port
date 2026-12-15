import SwiftUI
import UniformTypeIdentifiers
import UIKit
import XToolMobileCore

@main
struct XToolMobileApp: App {
    @UIApplicationDelegateAdaptor(MobileApplicationDelegate.self) private var appDelegate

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

private struct IPABuilderView: View {
    @State private var selectedTab: WorkspaceTab = .project
    @State private var savedProjects: [SavedMobileProject] = []
    @State private var projectLibraryError = ""
    @State private var projectImportError = ""
    @State private var showingProjectImportError = false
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
    @State private var showingPreviousBuild = false
    @State private var isBuildingProject = false
    @State private var projectBuildProgress: MobileBuildProgress?
    @State private var latestIPA: URL?
    @State private var latestSourceCheckout: IDEGitHubClient.Checkout?
    @State private var isRefreshingSource = false
    @State private var sourceRefreshMessage = ""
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

}

extension IPABuilderView {
    var body: some View {
        NavigationStack {
            WorkspaceTabContainer(
                selection: $selectedTab,
                project: {
                    ProjectLibraryHomeView(
                        projects: savedProjects,
                        errorMessage: projectLibraryError,
                        onRetry: loadProjects,
                        onCreate: { showingProjectCreation = true },
                        onOpen: openProject,
                        onDelete: deleteProject
                    )
                },
                appearance: {
                    gatedWorkspace {
                        appearanceWorkspace
                    }
                },
                build: {
                    gatedWorkspace {
                        buildWorkspace
                    }
                }
            )
            .navigationTitle(selectedTab.title)
            .navigationBarTitleDisplayMode(.large)
            .toolbar { workspaceToolbar }
        }
        .preferredColorScheme(preferredColorScheme)
        .alert("Couldn’t add project", isPresented: $showingProjectImportError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(projectImportError)
        }
        .onChange(of: appName) { newName in
            updateSelectedProjectName(newName)
        }
        .onChange(of: "\(versionMajor).\(versionMinor).\(versionPatch)") { _ in
            saveSelectedAppVersion()
        }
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
                WorkspaceSettingsView(
                    projects: savedProjects,
                    isBusy: isBuildingProject || isPreparingBundledRuntime || isPreparingManifest || githubClient.busy,
                    onDeleteAllData: resetAfterDeletingAllLocalData
                ) {
                    openAccountAfterSettings = true
                    showingSettings = false
                }
            }
        }
        .sheet(isPresented: $showingGitHubAccount) {
            IDEGitHubAccountView(client: githubClient)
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
                    appendLog("Saved project configuration: \(manifestURL.lastPathComponent)")
                    manifestSetupRoute = nil
                }
            }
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
                        VStack(spacing: 10) {
                            Image(systemName: "doc.text")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                            Text("No previous build log")
                                .font(.headline)
                            Text("A previous build report will appear here after a build.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding()
                    }
                }
                .navigationTitle("Previous Build")
                .navigationBarTitleDisplayMode(.inline)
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
        ToolbarItemGroup(placement: .navigationBarTrailing) {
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
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("Settings and account")

            if selectedTab == .project {
                Button {
                    showingProjectCreation = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Create project")
            }
        }
    }

    private var appearanceWorkspace: some View {
        Form {
            appDetailsSection
            appIconSection
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var buildWorkspace: some View {
        Form {
            projectAndBuildEnvironmentSections
            sourceControlSection

            Section("Build") {
                BuildActionSection(
                    isBuilding: isBuildingProject,
                    progress: progressValue,
                    phase: buildPhase,
                    completedSteps: completedSteps,
                    totalSteps: totalSteps,
                    isDisabled: isBuildingProject || isPreparingManifest || !hasBuildManifest,
                    onCancel: {
                        projectBuildProgress?.cancel()
                        appendLog("Cancellation requested. Waiting for the current native compiler step to finish.")
                    },
                    onBuild: { Task { await buildProjectIPA() } }
                )
            }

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

            BuildLogSection(
                lines: $logLines,
                hasPreviousReport: previousBuildLog != nil,
                onPreviousReport: { showingPreviousBuild = true }
            )
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var sourceControlSection: some View {
        Group {
            if let record = selectedProjectRecord,
               record.source == .github,
               let checkout = latestSourceCheckout {
                Section("Source Control") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Latest commit")
                            .font(.subheadline.weight(.semibold))

                        if let message = checkout.commitMessage, !message.isEmpty {
                            Text(message)
                                .font(.body)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        HStack(spacing: 8) {
                            Text(String(checkout.commit.prefix(8)))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                            Spacer()
                            if let date = checkout.commitDate,
                               let parsed = ISO8601DateFormatter().date(from: date) {
                                Text(parsed, style: .date)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Text("\(checkout.repository) · \(checkout.branch)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.vertical, 4)

                    HStack {
                        Spacer()
                        Button {
                            Task { await refreshSelectedProjectSource() }
                        } label: {
                            Group {
                                if isRefreshingSource {
                                    HStack(spacing: 8) {
                                        ProgressView()
                                        Text("Refreshing…")
                                    }
                                } else {
                                    Text("Refresh Source")
                                }
                            }
                            .frame(minWidth: 132, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .disabled(isRefreshingSource || isBuildingProject || githubClient.busy)
                    }

                    if !sourceRefreshMessage.isEmpty {
                        Text(sourceRefreshMessage)
                            .font(.footnote)
                            .foregroundStyle(sourceRefreshMessage.localizedCaseInsensitiveContains("failed") ? Color.red : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else if let record = selectedProjectRecord, record.source == .github {
                Section("Source Control") {
                    Text("GitHub commit information is not available for this project.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Button("Refresh Source") {
                        Task { await refreshSelectedProjectSource() }
                    }
                    .frame(minHeight: 44)
                    .buttonStyle(.bordered)
                    .disabled(isRefreshingSource || isBuildingProject || githubClient.busy)
                }
            }
        }
    }

    private func refreshSelectedProjectSource() async {
        guard let record = selectedProjectRecord,
              record.source == .github,
              let repository = record.repository,
              !repository.isEmpty else {
            sourceRefreshMessage = "This project does not have a GitHub source."
            return
        }

        isRefreshingSource = true
        sourceRefreshMessage = "Checking GitHub for changes…"
        defer { isRefreshingSource = false }

        do {
            try await githubClient.refreshSavedProject(
                repository: repository,
                branch: record.branch ?? "main",
                root: record.sourceRoot
            )
            latestSourceCheckout = IDEGitHubClient.checkout(in: record.sourceRoot)
            sourceRefreshMessage = githubClient.status
            let shortCommit = latestSourceCheckout.map { String($0.commit.prefix(8)) } ?? "unknown"
            appendLog("Source refreshed: \(repository) · \(shortCommit)")
        } catch {
            sourceRefreshMessage = "Refresh failed: \(error.localizedDescription)"
            appendLog("Source refresh failed: \(error.localizedDescription)")
        }
    }

    @ViewBuilder
    private var projectAndBuildEnvironmentSections: some View {
        if let record = selectedProjectRecord {
            Section("Project") {
                HStack(spacing: 12) {
                    if let iconPath = record.primaryIconPath,
                       let image = UIImage(contentsOfFile: iconPath) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        Image(systemName: "app")
                            .font(.title2)
                            .foregroundStyle(.tint)
                            .frame(width: 44, height: 44)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(record.name)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Text(record.source == .github ? (record.repository ?? "GitHub project") : "Files project")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                }

                if isPreparingManifest {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Preparing project configuration…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 36)
                } else if hasBuildManifest {
                    Label("XTool configuration ready", systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.green)
                } else {
                    Label("Project configuration needs attention", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)

                    if !manifestSetupReason.isEmpty {
                        Text(manifestSetupReason)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Button {
                    if let root = selectedProject?.root {
                        presentManifestSetup(for: root)
                    }
                } label: {
                    Text(hasBuildManifest ? "Edit Project Configuration" : "Complete Project Setup")
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(isPreparingManifest)
            }
        }

        Section("Build Environment") {
            HStack(spacing: 12) {
                if isPreparingBundledRuntime {
                    ProgressView()
                        .frame(width: 24, height: 24)
                } else {
                    Image(systemName: buildEnvironmentSymbol)
                        .font(.title3)
                        .foregroundStyle(buildEnvironmentReady ? .green : .secondary)
                        .frame(width: 24, height: 24)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(buildEnvironmentReady ? "Ready to Build" : "Build Environment")
                        .font(.body.weight(.medium))
                    Text(buildEnvironmentMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .padding(.vertical, 3)
        }
    }

    @ViewBuilder
    private func gatedWorkspace<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        if selectedProject == nil {
            ProjectRequiredWorkspaceView {
                withAnimation(.easeInOut(duration: 0.22)) {
                    selectedTab = .project
                }
            }
        } else {
            content()
        }
    }

    private var appDetailsSection: some View {
        AppDetailsSection(
            appName: $appName,
            versionMajor: $versionMajor,
            versionMinor: $versionMinor,
            versionPatch: $versionPatch,
            isDisabled: isBuildingProject
        )
    }

    private var appIconSection: some View {
        AppIconSectionView(
            appIconAssets: $appIconAssets,
            darkAppIconAssets: $darkAppIconAssets,
            tintedAppIconAssets: $tintedAppIconAssets,
            isBuildingProject: isBuildingProject,
            projectContainer: selectedProjectRecord?.containerURL,
            onPrimaryIconChanged: { updateProjectIcon($0, slot: .primary) },
            onDarkIconChanged: { updateProjectIcon($0, slot: .dark) },
            onTintedIconChanged: { updateProjectIcon($0, slot: .tinted) }
        )
    }

    private var outputSection: some View {
        Section("Output") {
            if let latestIPA {
                VStack(alignment: .leading, spacing: 13) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("IPA ready to export")
                            .font(.headline)
                        Spacer()
                        Text("Ready")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    }

                    Divider()

                    Text(latestIPA.lastPathComponent)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)

                    ShareLink(item: latestIPA) {
                        Text("Export IPA")
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                }
                .padding(.vertical, 4)
            }
        }
    }

}

extension IPABuilderView {
    private func loadProjects() {
        do {
            savedProjects = try MobileProjectLibraryStore.load()
            projectLibraryError = ""
            // The launch screen is the library. A project is activated only when the
            // user opens it, and version/unsaved editor values start clean each launch.
            selectedProjectID = nil
        } catch {
            projectLibraryError = error.localizedDescription
            appendLog("Could not load project library: \(error.localizedDescription)")
        }
    }

    private func resetAfterDeletingAllLocalData() throws {
        try githubClient.clearSavedCredentials()
        if let bundleIdentifier = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleIdentifier)
        }
        savedProjects = []
        selectedProjectID = nil
        pendingProjectDraft = nil
        projectLibraryError = ""
        previousBuildLog = nil
        latestSourceCheckout = nil
        sourceRefreshMessage = ""
        toolchain = nil
        attemptedRuntimeDiscovery = false
        runtimeStatus = "The SDK/runtime was deleted. It will be prepared again before the next build."
        selectedTab = .project
        resetTransientAppearance()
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

            // Files providers can vend coordinated, on-demand directories. Read
            // the complete selected folder while its security scope is active;
            // validating or copying it outside the coordination can see an
            // incomplete directory and produce a project that disappears later.
            var coordinationError: NSError?
            var importError: Error?
            var importedRecord: SavedMobileProject?
            let coordinator = NSFileCoordinator(filePresenter: nil)
            coordinator.coordinate(
                readingItemAt: url,
                options: .withoutChanges,
                error: &coordinationError
            ) { readableURL in
                do {
                    // Copy while the File Provider URL is coordinated and its
                    // security scope is active. Validate the app-owned copy,
                    // not the provider's temporary/virtual directory URL.
                    let record = try MobileProjectLibraryStore.create(
                        from: readableURL,
                        draft: draft
                    )
                    do {
                        try MobileProject(root: record.sourceRoot).validate()
                        importedRecord = record
                    } catch {
                        try? FileManager.default.removeItem(at: record.containerURL)
                        throw error
                    }
                } catch {
                    importError = error
                }
            }

            if let coordinationError { throw coordinationError }
            if let importError { throw importError }
            guard let record = importedRecord else {
                throw MobileProjectBuildError.invalid(
                    "The selected folder could not be copied. Choose the folder that contains the source files and try again."
                )
            }
            try registerProject(record)
            pendingProjectDraft = nil
        } catch {
            let message = error.localizedDescription
            appendLog("Could not import project from Files: \(message)")
            projectImportError = message
            showingProjectImportError = true
        }
    }

    private func adoptGitHubProject(at url: URL) {
        guard let draft = pendingProjectDraft else {
            appendLog("Choose New Project before importing a GitHub repository.")
            return
        }
        do {
            // GitHub downloads are staged in Documents/Projects. Validate the
            // completed checkout before moving it into its permanent UUID folder.
            try MobileProject(root: url).validate()
            let checkout = IDEGitHubClient.checkout(in: url)
            let record = try MobileProjectLibraryStore.create(
                from: url,
                draft: draft,
                repository: checkout?.repository,
                branch: checkout?.branch,
                adoptManagedImport: true
            )
            try registerProject(record)
            pendingProjectDraft = nil
        } catch {
            let message = error.localizedDescription
            appendLog("Could not add GitHub project to the library: \(message)")
            projectImportError = message
            showingProjectImportError = true
        }
    }

    private func registerProject(_ record: SavedMobileProject) throws {
        var updatedProjects = savedProjects.filter { $0.id != record.id }
        updatedProjects.insert(record, at: 0)

        do {
            // Persist first. Never show an imported project as successful when
            // its index/manifest could not be written and it would vanish later.
            try MobileProjectLibraryStore.save(updatedProjects)
        } catch {
            try? FileManager.default.removeItem(at: record.containerURL)
            throw error
        }

        savedProjects = try MobileProjectLibraryStore.load()
        projectLibraryError = ""
        openProject(record)
    }

    private func openProject(_ record: SavedMobileProject) {
        guard !isBuildingProject else { return }
        selectedProjectID = record.id
        appName = record.name
        let restoredVersion = persistedAppVersion(for: record)
        versionMajor = restoredVersion.major
        versionMinor = restoredVersion.minor
        versionPatch = restoredVersion.patch
        latestIPA = nil
        latestSourceCheckout = record.source == .github
            ? IDEGitHubClient.checkout(in: record.sourceRoot)
            : nil
        sourceRefreshMessage = ""
        let primaryIconDirectory = MobileProjectLibraryStore.iconDirectory(for: record, slot: .primary)
        appIconAssets = AppIconSelection.restore(
            from: primaryIconDirectory,
            prefix: MobileProjectIconSlot.primary.prefix
        )?.assets
        if appIconAssets == nil,
           let iconPath = record.primaryIconPath,
           let data = try? Data(contentsOf: URL(fileURLWithPath: iconPath)) {
            // SVG restoration may require WebKit and therefore suspends. Keep
            // project opening synchronous, then apply the result only if this
            // project is still selected when icon preparation finishes.
            Task { @MainActor in
                guard let prepared = try? await AppIconSelection.prepare(
                    data: data,
                    in: primaryIconDirectory,
                    prefix: MobileProjectIconSlot.primary.prefix
                ) else {
                    return
                }
                guard selectedProjectID == record.id else { return }
                appIconAssets = prepared.assets
                updateProjectIcon(
                    primaryIconDirectory.appendingPathComponent("Source.png").path,
                    slot: .primary
                )
            }
        }
        darkAppIconAssets = AppIconSelection.restore(
            from: MobileProjectLibraryStore.iconDirectory(for: record, slot: .dark),
            prefix: MobileProjectIconSlot.dark.prefix
        )?.assets
        tintedAppIconAssets = AppIconSelection.restore(
            from: MobileProjectLibraryStore.iconDirectory(for: record, slot: .tinted),
            prefix: MobileProjectIconSlot.tinted.prefix
        )?.assets
        logLines = ["Opened project: \(record.name)"]
        manifestSetupReason = ""
        withAnimation(.easeInOut(duration: 0.22)) {
            selectedTab = .appearance
        }

        var updated = record
        updated.lastOpenedAt = Date()
        do {
            try MobileProjectLibraryStore.update(updated, in: &savedProjects)
        } catch {
            appendLog("Could not update project usage: \(error.localizedDescription)")
        }

        if hasBuildManifest {
            appendLog("XTool project configuration found.")
        } else {
            prepareProjectManifest(in: record.sourceRoot, appName: record.name)
        }
        recoverPreviousBuildLog()
    }

    private func updateSelectedProjectName(_ name: String) {
        guard var record = selectedProjectRecord else { return }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, cleanName != record.name else { return }
        record.name = cleanName
        try? MobileProjectLibraryStore.update(record, in: &savedProjects)
    }

    private func persistedAppVersion(for record: SavedMobileProject) -> (major: Int, minor: Int, patch: Int) {
        let manifestURL = record.sourceRoot.appendingPathComponent(MobileAppManifest.filename)
        let manifestVersion: String? = (try? Data(contentsOf: manifestURL))
            .flatMap { try? JSONDecoder().decode(MobileAppManifest.self, from: $0) }
            .flatMap { $0.shortVersion }
        let version = record.appVersion ?? manifestVersion ?? "1.0.0"
        let values = version.split(separator: ".", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard values.count == 3, values.allSatisfy({ (0...100).contains($0) }) else {
            return (1, 0, 0)
        }
        return (values[0], values[1], values[2])
    }

    private func saveSelectedAppVersion() {
        guard let record = selectedProjectRecord else { return }
        let version = "\(versionMajor).\(versionMinor).\(versionPatch)"
        do {
            try persistAppVersion(version, for: record)
        } catch {
            appendLog("Could not save the project version: \(error.localizedDescription)")
        }
    }

    private func persistAppVersion(_ version: String, for record: SavedMobileProject) throws {
        let manifestURL = record.sourceRoot.appendingPathComponent(MobileAppManifest.filename)
        if FileManager.default.fileExists(atPath: manifestURL.path) {
            var manifest = try JSONDecoder().decode(
                MobileAppManifest.self,
                from: Data(contentsOf: manifestURL)
            )
            manifest.shortVersion = version
            manifest.buildVersion = version
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
        }

        var updatedRecord = record
        updatedRecord.appVersion = version
        try MobileProjectLibraryStore.update(updatedRecord, in: &savedProjects)
    }

    private func updateProjectIcon(_ path: String?, slot: MobileProjectIconSlot) {
        guard var record = selectedProjectRecord else { return }
        MobileProjectLibraryStore.setIconPath(path, slot: slot, on: &record)
        do {
            try MobileProjectLibraryStore.update(record, in: &savedProjects)
        } catch {
            appendLog("Could not save the project icon: \(error.localizedDescription)")
        }
    }

    private func deleteProject(_ record: SavedMobileProject) {
        do {
            try MobileProjectLibraryStore.remove(record, from: &savedProjects)
            if selectedProjectID == record.id {
                selectedProjectID = nil
                resetTransientAppearance()
            }
        } catch {
            appendLog("Could not delete project: \(error.localizedDescription)")
        }
    }

    private func presentGitHubAccountIfNeeded() {
        guard openAccountAfterSettings else { return }
        openAccountAfterSettings = false
        showingGitHubAccount = true
    }

    private func prepareProjectManifest(in root: URL, appName projectName: String? = nil) {
        isPreparingManifest = true
        manifestSetupReason = ""

        Task {
            do {
                let generatedURL = try await Task.detached(priority: .utility) {
                    try MobileAppManifestGenerator.createIfMissing(in: root, appName: projectName)
                }.value

                if let generatedURL {
                    let yamlConfiguration = try MobileXToolYAMLConfiguration.load(from: root)
                    let generatedAppURL = root.appendingPathComponent(
                        "XToolGenerated/XToolGeneratedApp.swift"
                    )
                    let usesPlaceholderApp = (try? String(contentsOf: generatedAppURL, encoding: .utf8))?
                        .contains("Text(\"App\")") == true
                    manifestSetupReason = usesPlaceholderApp
                        ? "Generated the configuration and a starter app entry point because no app entry point or root SwiftUI view was detected. Replace the generated placeholder with your app UI."
                        : "Generated the project configuration automatically."
                    if yamlConfiguration?.bundleIdentifier == nil {
                        manifestSetupReason +=
                            " The bundle identifier is a suggested com.example value; replace it before distribution."
                    }
                    if FileManager.default.fileExists(
                        atPath: root.appendingPathComponent("Package.swift").path
                    ) {
                        manifestSetupReason +=
                            " Package.swift was detected; external SwiftPM dependencies still need host preparation."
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
                appendLog("Automatic project configuration could not be completed: \(error.localizedDescription)")
                // Keep the project open. Manual configuration remains available
                // from the optional Project Configuration button.
            }
            isPreparingManifest = false
        }
    }

    private func presentManifestSetup(for root: URL) {
        manifestSetupRoute = ManifestSetupRoute(root: root)
    }

    private var selectedBuildIconAssets: MobileAppIconAssets? {
        guard appIconAssets != nil || darkAppIconAssets != nil || tintedAppIconAssets != nil else {
            return nil
        }
        return MobileAppIconAssets(
            primary: appIconAssets,
            dark: darkAppIconAssets,
            tinted: tintedAppIconAssets
        )
    }

    private func refreshProjectSourceIfNeeded(
        _ record: SavedMobileProject,
        project: MobileProject
    ) async throws {
        guard record.source == .github,
              let repository = record.repository,
              !repository.isEmpty else {
            return
        }
        appendLog("Checking GitHub for updates before building…")
        try await githubClient.refreshSavedProject(
            repository: repository,
            branch: record.branch ?? "main",
            root: project.root
        )
        latestSourceCheckout = IDEGitHubClient.checkout(in: project.root)
        appendLog("GitHub source is up to date.")
    }

    private func buildProjectIPA() async {
        guard !isBuildingProject else { return }

        if toolchain == nil {
            if !isPreparingBundledRuntime &&
                (!attemptedRuntimeDiscovery || runtimeStatus.hasPrefix("Could not prepare")) {
                attemptedRuntimeDiscovery = false
                discoverBundledRuntimeIfNeeded()
            }
            appendLog("The bundled iOS SDK/runtime is not ready. \(runtimeStatus) Build again when preparation finishes.")
            return
        }

        isBuildingProject = true
        defer {
            isBuildingProject = false
            projectBuildProgress = nil
        }

        do {
            try await MobileBackgroundExecution.shared.perform(
                title: "Building IPA",
                subtitle: selectedProjectRecord?.name ?? "XTool",
                onExpiration: {
                    projectBuildProgress?.cancel()
                }
            ) {
                try await buildProjectIPAWork()
            }
        } catch is CancellationError {
            appendLog("Build cancelled.")
        } catch {
            appendLog("Build failed: \(error.localizedDescription)")
        }
    }

    private func buildProjectIPAWork() async throws {
        guard let record = selectedProjectRecord,
              let project = selectedProject else {
            throw MobileProjectBuildError.invalid("Open a project from your project library before building.")
        }
        guard hasBuildManifest else {
            throw MobileProjectBuildError.invalid("This project needs xtool-mobile.json.")
        }
        guard let toolchain else {
            throw MobileProjectBuildError.invalid("The bundled iOS SDK/runtime is not ready. \(runtimeStatus)")
        }
        guard let engine = compilerEngine else {
            throw MobileProjectBuildError.invalid("The compiler engine is unavailable. \(compilerEngineStatus)")
        }
        guard engine.supportsClangFrontend, engine.supportsMachOLLD else {
            throw MobileProjectBuildError.invalid("The bundled compiler is missing its Clang frontend or Mach-O linker.")
        }

        do {
            try await refreshProjectSourceIfNeeded(record, project: project)

            _ = try MobileAppManifest.load(from: project.root)
            let selectedAppName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty ? record.name : appName.trimmingCharacters(in: .whitespacesAndNewlines)
            let selectedAppVersion = "\(versionMajor).\(versionMinor).\(versionPatch)"
            try persistAppVersion(selectedAppVersion, for: record)
            var updatedRecord = selectedProjectRecord ?? record
            updatedRecord.name = selectedAppName
            try MobileProjectLibraryStore.update(updatedRecord, in: &savedProjects)

            let output = record.buildsURL
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let buildFolderName = "Build #\(MobileProjectLibraryStore.nextBuildNumber(for: record))"
            let selectedAppIcon = selectedBuildIconAssets

            let progress = MobileBuildProgress()
            projectBuildProgress = progress
            latestIPA = nil
            buildPhase = "Preparing build"
            completedSteps = 0
            totalSteps = 1
            appendLog("Building \(selectedAppName) as \(buildFolderName)…")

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
                    appVersion: selectedAppVersion,
                    buildDirectoryName: buildFolderName
                )
            }

            while !progress.isFinished {
                for line in progress.drain() { appendLog(line) }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            for line in progress.drain() { appendLog(line) }

            let result = try await worker.value
            latestIPA = result.ipaURL
            appendLog("IPA ready to export: \(result.ipaURL.lastPathComponent)")
            appendLog("Saved build folder: \(buildFolderName)")
            recoverPreviousBuildLog()
        } catch {
            throw error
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
        guard let record = selectedProjectRecord else {
            previousBuildLog = nil
            return
        }
        let builds = record.buildsURL
        Task {
            do {
                let recovered = try await Task.detached(priority: .utility) {
                    try MobileBuildLogRecovery.latest(in: builds)
                }.value
                previousBuildLog = recovered
            } catch {
                appendLog("Could not recover the previous build log: \(error.localizedDescription)")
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
            MobileBackgroundExecution.shared.updateProgress(
                completed: completedSteps,
                total: max(totalSteps, 1),
                subtitle: line
            )
        }

        if line.hasPrefix("Build progress:"), let value = line.split(separator: " ").last {
            let parts = value.split(separator: "/")
            if parts.count == 2,
               let done = Int(parts[0]),
               let total = Int(parts[1]) {
                completedSteps = done
                totalSteps = max(total, 1)
                MobileBackgroundExecution.shared.updateProgress(
                    completed: done,
                    total: total,
                    subtitle: "Building · Step \(done) of \(total)"
                )
            }
        }
    }
}
