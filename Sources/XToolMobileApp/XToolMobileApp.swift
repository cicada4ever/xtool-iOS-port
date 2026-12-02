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

private enum WorkspaceTab: Hashable {
    case project
    case appearance
    case preview
    case build
}

private struct ManifestSetupRoute: Identifiable {
    let id = UUID()
    let root: URL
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
    @State private var project: MobileProject?
    @State private var selectedTab: WorkspaceTab = .project
    @State private var projectSourceIsGitHub = true
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var projectScopeURL: URL?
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

    @AppStorage("xtool.ipa.appName") private var appName = ""
    @AppStorage("xtool.ipa.versionMajor") private var versionMajor = 0
    @AppStorage("xtool.ipa.versionMinor") private var versionMinor = 0
    @AppStorage("xtool.ipa.versionPatch") private var versionPatch = 0
    @State private var showingVersionPicker = false
    @State private var draftVersionMajor = 0
    @State private var draftVersionMinor = 0
    @State private var draftVersionPatch = 0

    @StateObject private var githubClient = IDEGitHubClient()

    private var selectedProject: MobileProject? {
        project ?? githubClient.importedProjectURL.map { MobileProject(root: $0) }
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
        TabView(selection: $selectedTab) {
            NavigationStack {
                projectWorkspace
            }
            .tabItem {
                Label("Project", systemImage: "folder")
            }
            .tag(WorkspaceTab.project)

            NavigationStack {
                gatedWorkspace(title: "Appearance") {
                    appearanceWorkspace
                }
            }
            .tabItem {
                Label("Appearance", systemImage: "paintpalette")
            }
            .tag(WorkspaceTab.appearance)

            NavigationStack {
                gatedWorkspace(title: "Preview") {
                    PreviewCanvasView()
                }
                .toolbar(.hidden, for: .navigationBar)
            }
            .tabItem {
                Label("Preview", systemImage: "rectangle.on.rectangle")
            }
            .tag(WorkspaceTab.preview)

            NavigationStack {
                gatedWorkspace(title: "Build") {
                    buildWorkspace
                }
            }
            .tabItem {
                Label("Build", systemImage: "hammer")
            }
            .tag(WorkspaceTab.build)
        }
        .fileImporter(
            isPresented: $showingProjectImporter,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            importProject(result)
        }
        .sheet(isPresented: $showingGitHubImporter) {
            NavigationStack {
                IDEGitHubView(
                    onOpen: { url in
                        importProject(.success([url]))
                        showingGitHubImporter = false
                    },
                    client: githubClient
                )
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showingGitHubImporter = false }
                    }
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
            discoverCompilerEngineIfNeeded()
            discoverBundledRuntimeIfNeeded()
            recoverPreviousBuildLog()
        }
    }

    private var projectWorkspace: some View {
        Form {
            Section {
                Label("STEP 1 OF 4", systemImage: "1.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
                Text("Choose the source project you want to work on.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            projectSection

            if selectedProject != nil {
                Section {
                    Button {
                        selectedTab = .appearance
                    } label: {
                        Label("Continue to Appearance", systemImage: "arrow.right")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .disabled(isPreparingManifest || isBuildingProject)
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Project")
        .navigationBarTitleDisplayMode(.large)
    }

    private var appearanceWorkspace: some View {
        Form {
            Section {
                Label("STEP 2 OF 4", systemImage: "2.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
                Text("Customize the name, version, and app icon before building.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            appDetailsSection
            appIconSection

            Section {
                Button {
                    selectedTab = .preview
                } label: {
                    Label("Continue to Preview", systemImage: "arrow.right")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(isBuildingProject)
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var buildWorkspace: some View {
        Form {
            Section {
                Label("STEP 4 OF 4", systemImage: "4.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
                Text("Check the build environment, then create your unsigned IPA.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            buildEnvironmentSection

            if !hasBuildManifest {
                Section {
                    Label(
                        "Project setup is required before building.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.orange)

                    Button {
                        if let root = selectedProject?.root {
                            presentManifestSetup(for: root)
                        }
                    } label: {
                        Label("Complete project setup", systemImage: "slider.horizontal.3")
                    }
                    .disabled(isPreparingManifest || selectedProject == nil)
                }
            }

            if latestIPA != nil {
                outputSection
            }

            buildLogSection
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            buildActionBar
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

    private var projectSection: some View {
        Section("Project") {
            Picker("Source", selection: $projectSourceIsGitHub) {
                Text("GitHub").tag(true)
                Text("Files").tag(false)
            }
            .pickerStyle(.segmented)
            .disabled(isBuildingProject || githubClient.busy)

            if projectSourceIsGitHub {
                Button {
                    showingGitHubImporter = true
                } label: {
                    Label(
                        selectedProject == nil ? "Choose from GitHub…" : "Change GitHub Project…",
                        systemImage: "chevron.left.forwardslash.chevron.right"
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(isBuildingProject || githubClient.busy)
            } else {
                Button {
                    showingProjectImporter = true
                } label: {
                    Label(
                        selectedProject == nil ? "Choose Project…" : "Change Project…",
                        systemImage: "folder"
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(isBuildingProject)
            }

            if let project = selectedProject {
                LabeledContent("Selected") {
                    Text(project.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.trailing)
                }

                if isPreparingManifest {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Generating XTool configuration…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else if hasBuildManifest {
                    Label("XTool configuration ready", systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    if !manifestSetupReason.isEmpty {
                        Text(manifestSetupReason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Button {
                        presentManifestSetup(for: project.root)
                    } label: {
                        Label("Edit configuration", systemImage: "slider.horizontal.3")
                            .font(.footnote)
                    }
                    .buttonStyle(.plain)
                } else {
                    Label(
                        "Project configuration needs attention",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.footnote)
                    .foregroundStyle(.orange)

                    if !manifestSetupReason.isEmpty {
                        Text(manifestSetupReason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Button {
                        presentManifestSetup(for: project.root)
                    } label: {
                        Label("Complete project setup", systemImage: "slider.horizontal.3")
                            .font(.footnote)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Text("Choose a prepared project from GitHub or Files to get started.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var appDetailsSection: some View {
        Section("App Details") {
            TextField("App name", text: $appName)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .disabled(isBuildingProject)
                .accessibilityLabel("App name")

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

    private var buildEnvironmentSection: some View {
        Section("Build Environment") {
            HStack(spacing: 12) {
                if isPreparingBundledRuntime {
                    ProgressView()
                } else {
                    Image(systemName: buildEnvironmentSymbol)
                        .foregroundStyle(buildEnvironmentReady ? .green : .secondary)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(buildEnvironmentReady ? "Ready to build" : "Preparing build environment")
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
        Section {
            DisclosureGroup(isExpanded: $isLogExpanded) {
                VStack(alignment: .leading, spacing: 10) {
                    ScrollView {
                        Text(logLines.suffix(180).joined(separator: "\n"))
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .frame(height: 180)
                    .background(
                        Color(uiColor: .tertiarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )

                    HStack {
                        Button("Clear") {
                            logLines.removeAll()
                        }
                        Spacer()
                        if previousBuildLog != nil {
                            Button("Previous report") {
                                showingPreviousBuild = true
                            }
                        }
                    }
                    .font(.footnote)
                }
                .padding(.top, 8)
            } label: {
                Label("Build Log", systemImage: "terminal")
            }
        }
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
                        Text("\(completedSteps)/\(max(totalSteps, 1))")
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
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(Color(uiColor: .systemBackground))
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

    private func importProject(_ result: Result<[URL], Error>) {
        guard !isBuildingProject else {
            appendLog("Wait for the current build to finish before changing projects.")
            return
        }

        do {
            guard let url = try result.get().first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            let selected = MobileProject(root: url)

            do {
                try selected.validate()
            } catch {
                if scoped { url.stopAccessingSecurityScopedResource() }
                throw error
            }

            projectScopeURL?.stopAccessingSecurityScopedResource()
            project = selected
            projectScopeURL = scoped ? url : nil
            latestIPA = nil
            if appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                appName = (try? MobileAppManifest.load(from: url).name) ?? selected.name
            }

            appendLog("Project selected: \(selected.name)")
            if FileManager.default.fileExists(
                atPath: url.appendingPathComponent(MobileAppManifest.filename).path
            ) {
                manifestSetupReason = ""
                appendLog("XTool mobile build configuration found.")
            } else {
                appendLog("No xtool-mobile.json found. Detecting the app entry point and generating one automatically…")
                prepareProjectManifest(in: url)
            }
        } catch {
            appendLog("Could not open project: \(error)")
        }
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


private struct ProjectRequiredWorkspaceView: View {
    let onOpenProject: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(.secondary)

            VStack(spacing: 6) {
                Text("Import a project first")
                    .font(.title3.weight(.semibold))
                Text(
                    "This step unlocks after you import a project from GitHub " +
                    "or choose a project folder from Files."
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 320)

            Button(action: onOpenProject) {
                Label("Go to Project", systemImage: "arrow.left")
                    .frame(minWidth: 170)
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(28)
        .background(Color(uiColor: .systemGroupedBackground))
    }
}
