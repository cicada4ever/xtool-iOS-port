import SwiftUI
import UniformTypeIdentifiers
import PhotosUI
import UIKit
import XToolMobileCore

@main
struct XToolMobileApp: App {
    var body: some Scene {
        WindowGroup {
            IPABuilderView()
        }
    }
}

private struct BuilderCardSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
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

private struct LiquidGlassCapsuleModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content.background(
                Color(uiColor: .tertiarySystemGroupedBackground),
                in: Capsule()
            )
        }
    }
}

private struct IPABuilderView: View {
    @State private var project: MobileProject?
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

    private var hasBuildManifest: Bool {
        guard let project else { return false }
        return FileManager.default.fileExists(
            atPath: project.root.appendingPathComponent(MobileAppManifest.filename).path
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
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    projectCard
                    appDetailsCard
                    appIconCard
                    buildEnvironmentCard
                    buildCard
                    if latestIPA != nil {
                        outputCard
                    }
                    logCard
                }
                .frame(maxWidth: 620)
                .padding(16)
                .frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("IPA Builder")
            .navigationBarTitleDisplayMode(.large)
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
                            showingGitHubImporter = false
                            importProject(.success([url]))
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
            .sheet(isPresented: $showingVersionPicker) {
                versionPickerSheet
            }
            .sheet(isPresented: $showingPreviousBuild) {
                NavigationStack {
                    Group {
                        if let previousBuildLog {
                            ScrollView {
                                Text(previousBuildLog.preview)
                                    .font(.system(size: 12, design: .monospaced))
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

    private var projectCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeading("Project")

            if let project {
                HStack(spacing: 12) {
                    Image(systemName: "shippingbox.fill")
                        .font(.title2)
                        .foregroundStyle(.tint)
                        .frame(width: 44, height: 44)
                        .background(
                            Color.accentColor.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                        )

                    Text(project.name)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 0)
                }

                if !hasBuildManifest {
                    Label("Configuration missing", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            HStack(spacing: 10) {
                Button {
                    showingGitHubImporter = true
                } label: {
                    Label("GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                        .frame(maxWidth: .infinity)
                }
                .modifier(ProminentGlassButtonModifier())
                .disabled(isBuildingProject || githubClient.busy)

                Button {
                    showingProjectImporter = true
                } label: {
                    Label("Files", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isBuildingProject)
            }
        }
        .modifier(BuilderCardSurface())
    }

    private var appDetailsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading("App Details")

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Name")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("App name", text: $appName)
                        .font(.body)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .disabled(isBuildingProject)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 5) {
                    Text("Version")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(action: beginVersionSelection) {
                        Text(formattedAppVersion)
                            .font(.body.weight(.semibold))
                            .monospacedDigit()
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                    .modifier(LiquidGlassCapsuleModifier())
                    .disabled(isBuildingProject)
                    .accessibilityLabel("Version \(formattedAppVersion)")
                }
            }
        }
        .modifier(BuilderCardSurface())
    }

    private var appIconCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading("App Icon")

            HStack(spacing: 12) {
                Group {
                    if let appIconPreview {
                        Image(uiImage: appIconPreview)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 17, style: .continuous)
                                .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                            Image(systemName: "app.fill")
                                .font(.system(size: 31, weight: .regular))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 68, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                .accessibilityLabel(appIconAssets == nil ? "Project default app icon" : "Selected custom app icon")

                Spacer(minLength: 0)

                if appIconAssets != nil {
                    Button("Reset", role: .destructive, action: resetCustomAppIcon)
                        .font(.subheadline)
                        .disabled(isBuildingProject || isPreparingIcon)
                }
            }

            HStack(spacing: 8) {
                PhotosPicker(selection: $selectedPhotoIcon, matching: .images) {
                    Label("Photos", systemImage: "photo")
                }
                .buttonStyle(.bordered)
                .disabled(isBuildingProject || isPreparingIcon)

                Button {
                    showingIconImporter = true
                } label: {
                    Label("Files", systemImage: "folder")
                }
                .buttonStyle(.bordered)
                .disabled(isBuildingProject || isPreparingIcon)

                Menu {
                    ForEach(AppIconSelection.Preset.allCases) { preset in
                        Button {
                            chooseIconPreset(preset)
                        } label: {
                            Label(preset.title, systemImage: preset.symbolName)
                        }
                    }
                } label: {
                    Label("Presets", systemImage: "square.grid.2x2")
                }
                .buttonStyle(.bordered)
                .disabled(isBuildingProject || isPreparingIcon)
            }
            .controlSize(.regular)

            if isPreparingIcon {
                ProgressView()
                    .controlSize(.small)
            }

            if let iconSelectionError {
                Label(iconSelectionError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .modifier(BuilderCardSurface())
        .fileImporter(
            isPresented: $showingIconImporter,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            importAppIcon(result)
        }
    }

    private var buildEnvironmentCard: some View {
        HStack(spacing: 10) {
            if isPreparingBundledRuntime {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: buildEnvironmentSymbol)
                    .foregroundStyle(buildEnvironmentReady ? .green : .orange)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(buildEnvironmentReady ? "Build engine ready" : "Build engine")
                    .font(.subheadline.weight(.semibold))
                Text(buildEnvironmentMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .modifier(BuilderCardSurface())
    }

    private var buildCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: buildProjectIPA) {
                HStack(spacing: 10) {
                    if isBuildingProject {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: "hammer.fill")
                    }
                    Text(isBuildingProject ? "Building IPA…" : "Build IPA")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
            }
            .modifier(ProminentGlassButtonModifier())
            .controlSize(.large)
            .disabled(project == nil || isBuildingProject)

            if isBuildingProject {
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(value: progressValue)
                    HStack {
                        Text(buildPhase.isEmpty ? "Starting build…" : buildPhase)
                            .lineLimit(2)
                        Spacer()
                        Text("\(completedSteps)/\(max(totalSteps, 1))")
                            .monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    Button("Cancel build") {
                        projectBuildProgress?.cancel()
                        appendLog("Cancellation requested. Waiting for the current native compiler step to finish.")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .modifier(BuilderCardSurface())
    }

    private var outputCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading("Output")

            if let latestIPA {
                Label("Ready to export", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)

                Text(latestIPA.lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                ShareLink(item: latestIPA) {
                    Label("Export IPA", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .modifier(ProminentGlassButtonModifier())
                .controlSize(.large)
            }
        }
        .modifier(BuilderCardSurface())
    }

    private var logCard: some View {
        DisclosureGroup(isExpanded: $isLogExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                ScrollView {
                    Text(logLines.suffix(180).joined(separator: "\n"))
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(height: 190)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))

                HStack {
                    Button("Clear") {
                        logLines.removeAll()
                    }
                    .font(.caption)

                    Spacer()

                    if previousBuildLog != nil {
                        Button("Previous report") {
                            showingPreviousBuild = true
                        }
                        .font(.caption)
                    }
                }
            }
            .padding(.top, 8)
        } label: {
            Label("Build log", systemImage: "terminal")
                .font(.subheadline.weight(.semibold))
        }
        .modifier(BuilderCardSurface())
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.caption.weight(.bold))
            .foregroundStyle(.secondary)
            .tracking(0.7)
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

            if FileManager.default.fileExists(
                atPath: url.appendingPathComponent(MobileAppManifest.filename).path
            ) {
                appendLog("Project selected: \(selected.name)")
                appendLog("Mobile build configuration found.")
            } else {
                appendLog("Project selected: \(selected.name)")
                appendLog("Missing xtool-mobile.json. This project cannot be built until it is prepared.")
            }
        } catch {
            appendLog("Could not open project: \(error)")
        }
    }

    private func buildProjectIPA() {
        guard !isBuildingProject else { return }
        guard let project else {
            appendLog("Choose a project before building.")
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

    private func chooseIconPreset(_ preset: AppIconSelection.Preset) {
        do {
            try saveCustomAppIcon(AppIconSelection.presetData(for: preset))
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
