import SwiftUI
import UniformTypeIdentifiers
import PhotosUI
import Photos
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
        TabView {
            IPABuilderView()
                .tabItem {
                    Label("Build", systemImage: "hammer")
                }

            PreviewCanvasView()
                .tabItem {
                    Label("Preview", systemImage: "rectangle.on.rectangle")
                }
        }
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

private struct CompactGlassButtonModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

private struct IPABuilderView: View {
    @State private var project: MobileProject?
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
    @State private var showingManifestSetup = false
    @State private var manifestSetupRoot: URL?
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
    @State private var appIconPreview: UIImage?
    @State private var selectedPhotoIcon: PhotosPickerItem?
    @State private var showingIconImporter = false
    @State private var isPreparingIcon = false
    @State private var iconSelectionError: String?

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
        NavigationStack {
            Group {
                if verticalSizeClass == .compact || horizontalSizeClass == .regular {
                    landscapeLayout
                } else {
                    portraitLayout
                }
            }
            .navigationTitle("IPA Builder")
            .navigationBarTitleDisplayMode(verticalSizeClass == .compact ? .inline : .large)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                buildActionBar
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
                            // Commit the imported project to the builder state before dismissing
                            // the sheet, so the Build action always sees the completed selection.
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
            .sheet(isPresented: $showingManifestSetup) {
                NavigationStack {
                    if let root = manifestSetupRoot {
                        MobileAppManifestSetupView(root: root) { manifestURL in
                            if let data = try? Data(contentsOf: manifestURL),
                               let manifest = try? JSONDecoder().decode(MobileAppManifest.self, from: data) {
                                appName = manifest.name
                            }
                            manifestSetupReason = ""
                            appendLog("Saved project configuration: \(manifestURL.lastPathComponent)")
                            showingManifestSetup = false
                        }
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
                restoreCustomAppIcon()
                discoverCompilerEngineIfNeeded()
                discoverBundledRuntimeIfNeeded()
                recoverPreviousBuildLog()
            }
            .onChange(of: selectedPhotoIcon) { item in
                guard let item else { return }
                Task {
                    await importPhotoIcon(item)
                }
            }
        }
    }

    /// Portrait uses one native form with the primary action kept within thumb reach.
    private var portraitLayout: some View {
        Form {
            projectSection
            appDetailsSection
            appIconSection
            buildEnvironmentSection
            if latestIPA != nil {
                outputSection
            }
            buildLogSection
        }
        .scrollDismissesKeyboard(.interactively)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
    }

    /// Wide and landscape layouts place project details beside build status and output.
    private var landscapeLayout: some View {
        HStack(spacing: 0) {
            Form {
                projectSection
                appDetailsSection
            }
            .frame(maxWidth: .infinity)

            Form {
                appIconSection
                buildEnvironmentSection
                if latestIPA != nil {
                    outputSection
                }
                buildLogSection
            }
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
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
                        manifestSetupRoot = project.root
                        showingManifestSetup = true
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
                        manifestSetupRoot = project.root
                        showingManifestSetup = true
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
        Section("App Icon") {
            HStack(spacing: 16) {
                Group {
                    if let appIconPreview {
                        Image(uiImage: appIconPreview)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                            Image(systemName: "app.dashed")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 68, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityLabel(
                    appIconAssets == nil ? "Project default app icon" : "Selected custom app icon"
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text(appIconAssets == nil ? "Project icon" : "Custom icon selected")
                        .font(.subheadline.weight(.medium))
                    Text("Choose a photo or a file.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if appIconAssets != nil {
                    Button("Reset", role: .destructive, action: resetCustomAppIcon)
                        .font(.footnote)
                        .disabled(isBuildingProject || isPreparingIcon)
                }
            }

            iconPickerControls
                .disabled(isBuildingProject || isPreparingIcon)

            if isPreparingIcon {
                ProgressView("Preparing icon…")
                    .controlSize(.small)
            }

            if let iconSelectionError {
                Label(iconSelectionError, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .fileImporter(
            isPresented: $showingIconImporter,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            importAppIcon(result)
        }
    }

    private var iconPickerControls: some View {
        HStack(spacing: 10) {
            PhotosPicker(
                selection: $selectedPhotoIcon,
                matching: .images,
                photoLibrary: .shared()
            ) {
                Label("Photos", systemImage: "photo")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .contentShape(Rectangle())
            }
            .modifier(CompactGlassButtonModifier())
            .controlSize(.small)
            .frame(maxWidth: .infinity)

            Button {
                showingIconImporter = true
            } label: {
                Label("Files", systemImage: "folder")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .contentShape(Rectangle())
            }
            .modifier(CompactGlassButtonModifier())
            .controlSize(.small)
            .frame(maxWidth: .infinity)
        }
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
            .disabled(isBuildingProject)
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
                    manifestSetupReason = "Generated automatically. The default bundle identifier uses com.example; replace it before distribution."
                    if FileManager.default.fileExists(
                        atPath: root.appendingPathComponent("Package.swift").path
                    ) {
                        manifestSetupReason += " Package.swift was detected; external SwiftPM dependencies still need host preparation."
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

    private func restoreCustomAppIcon() {
        guard let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            return
        }

        let directory = applicationSupport.appendingPathComponent(
            "XToolMobileCustomAppIcon",
            isDirectory: true
        )
        guard let restored = AppIconSelection.restore(from: directory) else { return }
        appIconPreview = restored.preview
        appIconAssets = restored.assets
    }

    private func importPhotoIcon(_ item: PhotosPickerItem) async {
        isPreparingIcon = true
        defer {
            isPreparingIcon = false
            selectedPhotoIcon = nil
        }

        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                throw AppIconSelectionError.unsupportedImage
            }
            try saveCustomAppIcon(data)
        } catch {
            iconSelectionError = error.localizedDescription
        }
    }

    private func importAppIcon(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }

            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            if let fileSize = values.fileSize, fileSize > 25 * 1024 * 1024 {
                throw AppIconSelectionError.imageTooLarge
            }
            try saveCustomAppIcon(Data(contentsOf: url, options: .mappedIfSafe))
        } catch {
            iconSelectionError = error.localizedDescription
        }
    }

    private func saveCustomAppIcon(_ data: Data) throws {
        guard !isBuildingProject else { return }
        guard let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            throw AppIconSelectionError.renderingFailed
        }

        let directory = applicationSupport.appendingPathComponent(
            "XToolMobileCustomAppIcon",
            isDirectory: true
        )
        let prepared = try AppIconSelection.prepare(data: data, in: directory)
        appIconPreview = prepared.preview
        appIconAssets = prepared.assets
        iconSelectionError = nil
        appendLog("Custom app icon is ready and will be embedded in the next IPA.")
    }

    private func resetCustomAppIcon() {
        guard !isBuildingProject else { return }
        if let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first {
            let directory = applicationSupport.appendingPathComponent(
                "XToolMobileCustomAppIcon",
                isDirectory: true
            )
            try? FileManager.default.removeItem(at: directory)
        }
        appIconAssets = nil
        appIconPreview = nil
        selectedPhotoIcon = nil
        iconSelectionError = nil
        appendLog("App icon reset. Builds will use the project's existing icon.")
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
