import SwiftUI
import UniformTypeIdentifiers
import XToolMobileCore

struct MobileAppManifestSetupView: View {
    let root: URL
    var suggestedAppName: String? = nil
    let onCreated: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var discovery: MobileAppManifestGenerator.Discovery?
    @State private var appName = ""
    @State private var bundleIdentifier = ""
    @State private var deploymentTarget = "16.0"
    @State private var targetName = ""
    @State private var entryPointPath = ""
    @State private var frameworksText = ""
    @State private var resourcesText = ""
    @State private var sourcePathsText = ""
    @State private var headerPathsText = ""
    @State private var infoPlistPath = ""
    @State private var manualEntryPointIsValid = false
    @State private var isScanning = true
    @State private var isSaving = false
    @State private var errorMessage = ""
    @State private var showingXToolYAMLImporter = false

    private var canSave: Bool {
        guard let discovery,
              !appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !deploymentTarget.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        let hasLaunchableEntryPoint =
            discovery.entryPoints.contains(where: { $0.path == entryPointPath }) ||
            manualEntryPointIsValid
        return hasLaunchableEntryPoint && !isScanning && !isSaving
    }

    var body: some View {
        Form {
            Section {
                TextField("App name", text: $appName)
                    .textInputAutocapitalization(.words)

                TextField("com.example.myapp", text: $bundleIdentifier)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                TextField("16.0", text: $deploymentTarget)
                    .keyboardType(.decimalPad)
            } header: {
                Text("App details")
            } footer: {
                Text(
                    "The bundle identifier is generated automatically. Replace the " +
                    "com.example placeholder with your own identifier before distributing the app."
                )
            }

            Section("Build inputs") {
                TextField("Source files or folders (one per line)", text: $sourcePathsText, axis: .vertical)
                    .lineLimit(3...7)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Header search folders (one per line)", text: $headerPathsText, axis: .vertical)
                    .lineLimit(1...4)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Info.plist path (optional)", text: $infoPlistPath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Additional frameworks (comma separated)", text: $frameworksText, axis: .vertical)
                    .lineLimit(1...3)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Resource paths (one per line)", text: $resourcesText, axis: .vertical)
                    .lineLimit(2...5)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Text("Detected frameworks and files are prefilled. Add anything the scanner could not identify, using paths relative to the project folder.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Existing XTool configuration") {
                Button {
                    showingXToolYAMLImporter = true
                } label: {
                    Label("Choose xtool.yml / .yaml", systemImage: "doc.badge.gearshape")
                }
                Text("If your project already has an XTool YAML file, select it here. Its bundle ID and resource paths will be applied automatically.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                if isScanning {
                    ProgressView("Scanning project files…")
                } else if let discovery {
                    if discovery.entryPoints.count > 1 {
                        Picker("App entry point", selection: $entryPointPath) {
                            ForEach(discovery.entryPoints) { item in
                                Text(item.path).tag(item.path)
                            }
                        }
                        .onChange(of: entryPointPath) { selectedPath in
                            if let item = discovery.entryPoints.first(where: { $0.path == selectedPath }) {
                                targetName = item.typeName
                            }
                            validateManualEntryPoint(selectedPath, discovery: discovery)
                        }
                    } else if let entryPoint = discovery.entryPoints.first {
                        LabeledContent("App entry point") {
                            Text(entryPoint.path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                                .lineLimit(2)
                        }
                    } else if !discovery.sourceFiles.isEmpty {
                        Picker("App source file", selection: $entryPointPath) {
                            ForEach(discovery.sourceFiles, id: \.self) { path in
                                Text(path).tag(path)
                            }
                        }
                        .onChange(of: entryPointPath) { selectedPath in
                            targetName = URL(fileURLWithPath: selectedPath)
                                .deletingPathExtension()
                                .lastPathComponent
                            validateManualEntryPoint(selectedPath, discovery: discovery)
                        }
                        Text("No launch point was detected automatically. Select the file containing @main, main.swift, a native main() function, or your root SwiftUI View.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("No supported Swift, C, or Objective-C source files were found. You can still review the project, but it cannot be configured as a native app target yet.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    TextField("Entry point file path", text: $entryPointPath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: entryPointPath) { selectedPath in
                            validateManualEntryPoint(selectedPath, discovery: discovery)
                        }

                    TextField("App target name", text: $targetName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    LabeledContent("Source files") {
                        Text("\(discovery.sourceFiles.count)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    if discovery.hasSwiftPackageManifest {
                        Label("Package.swift detected", systemImage: "shippingbox")
                            .foregroundStyle(.secondary)
                        Text(
                            "This generator does not resolve SwiftPM dependencies or run " +
                            "package plugins. Projects using external packages still need " +
                            "the host preparation workflow."
                        )
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(discovery.buildWarnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text(errorMessage.isEmpty ? "The source tree could not be scanned." : errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Build target")
            } footer: {
                Text(
                    "XTool detects Swift, C and Objective-C sources, likely app entry points, " +
                    "framework imports and conventional resource folders. Review the detected paths before saving."
                )
            }

            if !errorMessage.isEmpty && !isScanning {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle("Project Configuration")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    saveManifest()
                } label: {
                    if isSaving {
                        ProgressView()
                    } else {
                        Text("Save")
                    }
                }
                .disabled(!canSave)
            }
        }
        .fileImporter(
            isPresented: $showingXToolYAMLImporter,
            allowedContentTypes: [
                UTType(filenameExtension: "yml") ?? .data,
                UTType(filenameExtension: "yaml") ?? .data
            ],
            allowsMultipleSelection: false
        ) { result in
            importXToolYAML(result)
        }
        .task {
            await scanProject()
        }
    }

    private func importXToolYAML(_ result: Result<[URL], Error>) {
        do {
            guard let selectedURL = try result.get().first else { return }
            let hasAccess = selectedURL.startAccessingSecurityScopedResource()
            defer {
                if hasAccess { selectedURL.stopAccessingSecurityScopedResource() }
            }
            let data = try Data(contentsOf: selectedURL)
            guard let contents = String(data: data, encoding: .utf8) else {
                throw MobileProjectBuildError.invalid("The selected YAML file is not valid UTF-8 text.")
            }
            let configuration = try MobileXToolYAMLConfiguration.parse(contents)
            let destination = root.appendingPathComponent("xtool.yml")
            try data.write(to: destination, options: .atomic)
            if let bundleIdentifier = configuration.bundleIdentifier {
                self.bundleIdentifier = bundleIdentifier
            }
            if !configuration.resources.isEmpty {
                resourcesText = configuration.resources.joined(separator: "\n")
            }
            errorMessage = "Imported \(selectedURL.lastPathComponent). Save the configuration to apply its settings."
        } catch {
            errorMessage = "Could not use the selected XTool YAML file: \(error.localizedDescription)"
        }
    }

    private func scanProject() async {
        isScanning = true
        errorMessage = ""

        do {
            let result = try await Task.detached(priority: .utility) {
                let discovery = try MobileAppManifestGenerator.discover(in: root)
                let manifestURL = root.appendingPathComponent(MobileAppManifest.filename)
                let existing: MobileAppManifest?
                if let data = try? Data(contentsOf: manifestURL) {
                    existing = try? JSONDecoder().decode(MobileAppManifest.self, from: data)
                } else {
                    existing = nil
                }
                return (discovery, existing)
            }.value

            discovery = result.0
            appName = result.1?.name ?? suggestedAppName ?? result.0.projectName
            let yamlConfiguration = (try? MobileXToolYAMLConfiguration.load(from: root)) ?? nil
            bundleIdentifier = yamlConfiguration?.bundleIdentifier ??
                result.1?.bundleIdentifier ??
                MobileAppManifestGenerator.suggestedBundleIdentifier(for: appName)
            deploymentTarget = result.1?.deploymentTarget ?? "16.0"
            targetName = result.1?.executableTarget ??
                result.0.entryPoints.first?.typeName ??
                result.0.sourceFiles.first.map {
                    URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent
                } ?? "App"
            frameworksText = (result.1?.frameworks ?? result.0.frameworks).joined(separator: ", ")
            let yamlResources = yamlConfiguration?.resources ?? []
            let selectedResources = !yamlResources.isEmpty
                ? yamlResources
                : (result.1?.resources?.map(\.path) ?? result.0.resourcePaths)
            resourcesText = selectedResources.joined(separator: "\n")
            sourcePathsText = (result.1?.targets.first?.sources ?? result.0.sourceFiles).joined(separator: "\n")
            headerPathsText = (result.1?.targets.first?.headerSearchPaths ?? []).joined(separator: "\n")
            infoPlistPath = result.1?.infoPlist ?? result.0.infoPlistPath ?? ""

            if let existing = result.1,
               let existingTarget = existing.targets.first,
               let selected = result.0.entryPoints.first(where: { existingTarget.sources.contains($0.path) }) {
                entryPointPath = selected.path
            } else {
                entryPointPath = result.0.entryPoints.first?.path ?? result.0.sourceFiles.first ?? ""
            }
            validateManualEntryPoint(entryPointPath, discovery: result.0)
        } catch {
            errorMessage = error.localizedDescription
        }

        isScanning = false
    }

    private func validateManualEntryPoint(
        _ path: String,
        discovery: MobileAppManifestGenerator.Discovery
    ) {
        guard !discovery.entryPoints.contains(where: { $0.path == path }),
              discovery.sourceFiles.contains(path),
              !path.isEmpty else {
            manualEntryPointIsValid = false
            return
        }
        let url = root.appendingPathComponent(path)
        if url.lastPathComponent == "main.swift" {
            manualEntryPointIsValid = true
            return
        }
        guard let source = try? String(contentsOf: url, encoding: .utf8) else {
            manualEntryPointIsValid = false
            return
        }
        let ext = url.pathExtension.lowercased()
        if ["c", "m", "mm", "cc", "cpp", "cxx"].contains(ext) {
            manualEntryPointIsValid = source.range(
                of: #"(?m)^\s*(?:int|void)\s+main\s*\("#,
                options: .regularExpression
            ) != nil
            return
        }
        let containsAppEntry = source.range(
            of: #"(?m)^\s*@(?:main|UIApplicationMain)\b"#,
            options: .regularExpression
        ) != nil
        let containsRootView = source.range(
            of: #"(?:struct|class)[ \t]+[A-Za-z_][A-Za-z0-9_]*(?:<[A-Za-z0-9_, :]+>)?[ \t]*:[^\n{]*\bView\b"#,
            options: .regularExpression
        ) != nil
        manualEntryPointIsValid = containsAppEntry || containsRootView
    }

    private func saveManifest() {
        guard let discovery else { return }
        let hasDetectedEntryPoint = discovery.entryPoints.contains(where: { $0.path == entryPointPath })
        guard hasDetectedEntryPoint || manualEntryPointIsValid else {
            errorMessage = "Choose a source file containing @main, main.swift, a native main() function, or the real root SwiftUI View. XTool will not create a placeholder app."
            return
        }

        isSaving = true
        errorMessage = ""

        do {
            let selectedEntryPoint = entryPointPath
            let selectedTargetName = targetName.trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty ? "XToolGeneratedApp" : targetName
            let url = try MobileAppManifestGenerator.create(
                in: root,
                discovery: discovery,
                configuration: MobileAppManifestGenerator.Configuration(
                    entryPointPath: selectedEntryPoint,
                    appName: appName,
                    bundleIdentifier: bundleIdentifier,
                    deploymentTarget: deploymentTarget,
                    targetName: selectedTargetName,
                    additionalFrameworks: frameworksText
                        .components(separatedBy: CharacterSet(charactersIn: ",\n"))
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty },
                    resourcePaths: resourcesText
                        .components(separatedBy: .newlines)
                        .flatMap { $0.components(separatedBy: ",") }
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty },
                    sourcePaths: sourcePathsText
                        .components(separatedBy: .newlines)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty },
                    headerSearchPaths: headerPathsText
                        .components(separatedBy: .newlines)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty },
                    infoPlistPath: infoPlistPath
                ),
                overwriteExisting: true
            )
            onCreated(url)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }

        isSaving = false
    }
}
