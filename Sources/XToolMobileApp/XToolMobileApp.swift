import SwiftUI
import UniformTypeIdentifiers
import XToolMobileCore

@main
struct XToolMobileApp: App {
    var body: some Scene {
        WindowGroup {
            IPABuilderView()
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
                VStack(alignment: .leading, spacing: 20) {
                    projectCard
                    buildEnvironmentCard
                    buildCard
                    outputCard
                    logCard
                }
                .frame(maxWidth: 620)
                .padding(18)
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
                                Text("A saved build log will appear here after a build.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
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
                            Button("Done") { showingBuildLog = false }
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
    }

    private var projectCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeading("Project")

            if let project {
                HStack(spacing: 12) {
                    Image(systemName: "shippingbox.fill")
                        .font(.title2)
                        .foregroundStyle(.tint)
                        .frame(width: 46, height: 46)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(project.name)
                            .font(.headline)
                            .lineLimit(1)
                        Text(project.root.path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                }

                Label(
                    hasBuildManifest ? "Prepared for IPA building" : "Build configuration missing",
                    systemImage: hasBuildManifest ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .font(.subheadline.weight(.medium))
                .foregroundStyle(hasBuildManifest ? .green : .orange)

                if !hasBuildManifest {
                    Text("This project needs an xtool-mobile.json file. SwiftPM projects must be prepared on a Mac before building on this device.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Choose a project from GitHub or Files. XTool will build it into an unsigned iOS IPA.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button {
                    showingGitHubImporter = true
                } label: {
                    Label("GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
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
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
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
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15))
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
            .buttonStyle(.borderedProminent)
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
            } else if project == nil {
                Text("Select a project to enable building.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !buildEnvironmentReady {
                Text("The build button is available, but the build engine must finish preparing before an IPA can be produced.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var outputCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading("Output")

            if let latestIPA {
                Label("IPA successfully created", systemImage: "checkmark.circle.fill")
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
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            } else {
                Text("Your unsigned IPA will appear here when the build completes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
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
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.caption.weight(.bold))
            .foregroundStyle(.secondary)
            .tracking(0.7)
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
            showingPreviousBuild = true
            return
        }
        guard let toolchain else {
            appendLog("Build stopped: the bundled iOS SDK/runtime is not ready. \(runtimeStatus)")
            showingPreviousBuild = true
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
            let documents = try FileManager.default.url(
                for: .documentDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            let output = documents.appendingPathComponent("Builds", isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

            let progress = MobileBuildProgress()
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
                        isCancelled: { progress.isCancelled }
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
                runtimeStatus = "Could not prepare the bundled iOS SDK: \(error.localizedDescription)"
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
