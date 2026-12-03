import SwiftUI
import XToolMobileCore

struct MobileAppManifestSetupView: View {
    let root: URL
    let onCreated: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var discovery: MobileAppManifestGenerator.Discovery?
    @State private var appName = ""
    @State private var bundleIdentifier = ""
    @State private var deploymentTarget = "16.0"
    @State private var targetName = ""
    @State private var entryPointPath = ""
    @State private var manualEntryPointIsValid = false
    @State private var isScanning = true
    @State private var isSaving = false
    @State private var errorMessage = ""

    private var canSave: Bool {
        guard let discovery,
              discovery.swiftSources.contains(entryPointPath),
              (discovery.entryPoints.contains(where: { $0.path == entryPointPath }) || manualEntryPointIsValid),
              !appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !targetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !deploymentTarget.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return !isScanning && !isSaving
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

            Section {
                if isScanning {
                    ProgressView("Scanning Swift sources…")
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
                    } else if !discovery.swiftSources.isEmpty {
                        Picker("App source file", selection: $entryPointPath) {
                            ForEach(discovery.swiftSources, id: \.self) { path in
                                Text(path).tag(path)
                            }
                        }
                        .onChange(of: entryPointPath) { selectedPath in
                            if let entryPoint = discovery.entryPoints.first(where: { $0.path == selectedPath }) {
                                targetName = entryPoint.typeName
                            } else {
                                targetName = URL(fileURLWithPath: selectedPath)
                                    .deletingPathExtension()
                                    .lastPathComponent
                            }
                            validateManualEntryPoint(selectedPath, discovery: discovery)
                        }
                        Text(
                            "No entry point was detected automatically. Choose the Swift " +
                            "file that contains your app's @main declaration."
                        )
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(
                            "No app entry point was detected. XTool will generate an app wrapper " +
                            "when it finds a root SwiftUI View. If the app uses a custom launch flow, " +
                            "select a Swift file containing @main or main.swift."
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        if !manualEntryPointIsValid {
                            Label(
                                "The selected source file is not a recognized launch entry point.",
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .font(.caption)
                            .foregroundStyle(.orange)
                        }
                    }

                    TextField("App target name", text: $targetName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    LabeledContent("Swift files") {
                        Text("\(discovery.swiftSources.count)")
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
                } else {
                    Text(errorMessage.isEmpty ? "The source tree could not be scanned." : errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Build target")
            } footer: {
                Text(
                    "XTool includes the detected Swift sources in one executable target " +
                    "and links the Apple frameworks it can identify."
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
        .task {
            await scanProject()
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
            appName = result.1?.name ?? result.0.projectName
            bundleIdentifier = result.1?.bundleIdentifier ?? result.0.suggestedBundleIdentifier
            deploymentTarget = result.1?.deploymentTarget ?? "16.0"
            targetName = result.1?.executableTarget ??
                result.0.entryPoints.first?.typeName ??
                result.0.swiftSources.first.map {
                    URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent
                } ?? "App"

            if let existing = result.1,
               let existingTarget = existing.targets.first,
               let selected = result.0.entryPoints.first(where: { existingTarget.sources.contains($0.path) }) {
                entryPointPath = selected.path
            } else {
                entryPointPath = result.0.entryPoints.first?.path ?? result.0.swiftSources.first ?? ""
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
        manualEntryPointIsValid = source.range(
            of: #"(?m)^\\s*@(?:main|UIApplicationMain)\\b"#,
            options: .regularExpression
        ) != nil
    }

    private func saveManifest() {
        guard let discovery else { return }
        isSaving = true
        errorMessage = ""

        do {
            let url = try MobileAppManifestGenerator.create(
                in: root,
                discovery: discovery,
                configuration: MobileAppManifestGenerator.Configuration(
                    entryPointPath: entryPointPath,
                    appName: appName,
                    bundleIdentifier: bundleIdentifier,
                    deploymentTarget: deploymentTarget,
                    targetName: targetName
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
