import Foundation

private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw MobileProjectBuildError.invalid("TEST FAILED: " + message) }
}

private final class RecordingCompiler: MobileProjectCompiler, @unchecked Sendable {
    let supportsClangFrontend = true
    let supportsMachOLLD = true
    let location = URL(fileURLWithPath: "/unused/libXToolCompilerEngine.dylib")
    var modules: [String] = []
    var failModule: String?
    var obstructLinkOutput = false
    var swiftArguments: [[String]] = []
    var linkArguments: [String] = []
    func runSwiftFrontend(arguments: [String], diagnosticsURL: URL?) throws -> MobileBuildResult {
        try require(diagnosticsURL != nil, "Swift diagnostic capture has a persistent destination")
        try Data("Swift job started\n".utf8).write(to: diagnosticsURL!)
        func value(_ option: String) -> String { arguments[arguments.firstIndex(of: option)! + 1] }
        let name = value("-module-name")
        modules.append(name)
        swiftArguments.append(arguments)
        if name == failModule { return MobileBuildResult(standardError: Data("Expected compiler error".utf8), exitCode: 1) }
        try Data("object".utf8).write(to: URL(fileURLWithPath: value("-o")))
        try Data("module".utf8).write(to: URL(fileURLWithPath: value("-emit-module-path")))
        if obstructLinkOutput {
            let work = URL(fileURLWithPath: value("-emit-module-path")).deletingLastPathComponent().deletingLastPathComponent()
            try FileManager.default.createDirectory(at: work.appendingPathComponent("Products/HelloApp"), withIntermediateDirectories: true)
        }
        return MobileBuildResult()
    }
    func runClangFrontend(arguments: [String], diagnosticsURL: URL?) throws -> MobileBuildResult {
        try Data("C object".utf8).write(to: URL(fileURLWithPath: arguments[arguments.firstIndex(of: "-o")! + 1]))
        return MobileBuildResult()
    }
    func runMachOLLD(arguments: [String], diagnosticsURL: URL?) throws -> MobileBuildResult {
        try require(diagnosticsURL != nil, "linker diagnostic capture has a persistent destination")
        linkArguments = arguments
        let output = URL(fileURLWithPath: arguments[arguments.firstIndex(of: "-o")! + 1])
        try require(!FileManager.default.fileExists(atPath: output.path), "link output must be an unused file path, not a target folder")
        try Data([0xcf, 0xfa, 0xed, 0xfe, 0x0c, 0, 0, 1, 0, 0, 0, 0, 2, 0, 0, 0]).write(to: output)
        return MobileBuildResult()
    }
}

@main struct ProjectPipelineChecks {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("xtool-project-tests-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try manifestGeneratorChecks(in: root.appendingPathComponent("ManifestGeneratorChecks"))
        try workspaceChecks(in: root.appendingPathComponent("WorkspaceChecks"))
        let project = try MobileAppStarter.create(in: root)
        let toolchain = PreparedToolchain(root: root.appendingPathComponent("SDKFixture"))
        try fm.createDirectory(at: toolchain.iPhoneOSPlatform.appendingPathComponent("Developer/SDKs/iPhoneOS26.5.sdk"), withIntermediateDirectories: true)
        try fm.createDirectory(at: toolchain.toolchainDirectory.appendingPathComponent("usr/lib/swift/iphoneos"), withIntermediateDirectories: true)
        func runtimeArchive(_ relativePath: String, contents: String = "fixture archive") throws -> URL {
            let url = toolchain.toolchainDirectory.appendingPathComponent(relativePath).resolvingSymlinksInPath()
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: url)
            return url
        }
        let runtime = try runtimeArchive("usr/lib/swift/clang/lib/darwin/libclang_rt.ios.a")
        let engine = RecordingCompiler()
        let output = try MobileProjectBuilder.build(project: project, toolchain: toolchain, engine: engine,
            outputDirectory: root.appendingPathComponent("Success"))
        try require(engine.modules == ["Greeting", "HelloApp"], "dependency compiled before app")
        try require(engine.swiftArguments[1].filter { $0.hasSuffix(".swift") }.count == 2, "all app files compiled together")
        try require(engine.swiftArguments.allSatisfy { $0.contains("prefer-serialized") && !$0.contains("only-serialized") }, "prebuilt loader remains enabled")
        try require(engine.linkArguments.contains("-no_adhoc_codesign"), "unsigned link")
        try require(engine.linkArguments.filter { $0.hasSuffix(".o") }.count == 2, "link all targets")
        let linkedExecutable = URL(fileURLWithPath: engine.linkArguments[engine.linkArguments.firstIndex(of: "-o")! + 1])
        try require(linkedExecutable.lastPathComponent == "HelloApp" && linkedExecutable.deletingLastPathComponent().lastPathComponent == "Products", "product uses separate output directory")
        try require(engine.linkArguments.filter { $0.hasSuffix(".o") }.allSatisfy { $0.contains("/Targets/") }, "target intermediates are separate from products")
        try require(engine.linkArguments.contains(runtime.path), "link iOS builtins for availability checks")
        try require(engine.linkArguments.firstIndex(of: runtime.path)! > engine.linkArguments.lastIndex(where: { $0.hasSuffix(".o") })!, "builtins follow object inputs")
        try require(!engine.linkArguments.contains { $0.hasSuffix("usr/lib/system") }, "omit missing SDK library directory")
        let ipaData = try Data(contentsOf: output.ipaURL)
        try require(output.ipaURL.lastPathComponent == "HelloApp.ipa", "default IPA filename uses the app name only")
        try require(ipaData.starts(with: [0x50, 0x4b, 0x03, 0x04]), "ZIP archive written")
        try require(ipaData.range(of: Data("Payload/HelloApp.app/Info.plist".utf8)) != nil, "IPA payload layout")

        let iconFixtureDirectory = root.appendingPathComponent("AppIconFixture", isDirectory: true)
        try fm.createDirectory(at: iconFixtureDirectory, withIntermediateDirectories: true)
        let iconNames = [
            "XToolCustomIcon60@2x.png",
            "XToolCustomIcon60@3x.png",
            "XToolCustomIcon76.png",
            "XToolCustomIcon76@2x.png",
            "XToolCustomIcon83.5@2x.png",
            "XToolCustomIcon1024.png",
        ]
        let iconFiles = try iconNames.map { name -> MobileIPAFile in
            let url = iconFixtureDirectory.appendingPathComponent(name)
            try Data("PNG fixture: \(name)".utf8).write(to: url)
            return MobileIPAFile(sourceURL: url, relativePath: name)
        }
        let iconBuild = try MobileProjectBuilder.build(
            project: project,
            toolchain: toolchain,
            engine: RecordingCompiler(),
            outputDirectory: root.appendingPathComponent("IconSuccess"),
            appIcon: MobileAppIconAssets(files: iconFiles, iconFileNames: iconNames)
        )
        let iconIPAData = try Data(contentsOf: iconBuild.ipaURL)
        try require(
            iconIPAData.range(of: Data("Payload/HelloApp.app/XToolCustomIcon60@2x.png".utf8)) != nil,
            "selected app icon PNG is embedded in the app bundle"
        )
        try require(
            iconIPAData.range(of: Data("Payload/HelloApp.app/XToolCustomIcon1024.png".utf8)) != nil,
            "large app icon PNG is embedded in the app bundle"
        )
        for plistKey in ["CFBundleIcons", "CFBundleIcons~ipad", "CFBundlePrimaryIcon", "CFBundleIconFiles"] {
            try require(iconIPAData.range(of: Data(plistKey.utf8)) != nil, "generated Info.plist contains \(plistKey)")
        }
        for iconName in iconNames {
            try require(iconIPAData.range(of: Data(iconName.utf8)) != nil, "Info.plist references \(iconName)")
        }

        let identityBuild = try MobileProjectBuilder.build(
            project: project,
            toolchain: toolchain,
            engine: RecordingCompiler(),
            outputDirectory: root.appendingPathComponent("IdentitySuccess"),
            appName: "Example App",
            appVersion: "12.34.56"
        )
        let identityIPA = try Data(contentsOf: identityBuild.ipaURL)
        try require(identityBuild.ipaURL.lastPathComponent == "Example App.ipa", "IPA filename uses the selected app name")
        for metadata in ["CFBundleDisplayName", "CFBundleName", "CFBundleShortVersionString", "CFBundleVersion", "12.34.56", "Example App"] {
            try require(identityIPA.range(of: Data(metadata.utf8)) != nil, "selected app identity includes \(metadata)")
        }

        let buildLog = try String(contentsOf: output.logURL, encoding: .utf8)
        try require(buildLog.contains(runtime.path) && buildLog.contains("Linker arguments:"), "log runtime selection and linker job")
        let recoveredSuccess = try MobileBuildLogRecovery.latest(in: root.appendingPathComponent("Success"))
        try require(recoveredSuccess != nil && recoveredSuccess?.wasInterrupted == false, "completed build is not reported as interrupted")
        let successReport = try String(contentsOf: recoveredSuccess!.reportURL, encoding: .utf8)
        try require(successReport.contains("===== Targets/HelloApp/swift.stderr ====="), "recover native diagnostics from new target layout")

        let obstructedEngine = RecordingCompiler()
        obstructedEngine.obstructLinkOutput = true
        do {
            _ = try MobileProjectBuilder.build(project: project, toolchain: toolchain, engine: obstructedEngine,
                outputDirectory: root.appendingPathComponent("ObstructedOutput"))
            throw NSError(domain: "Occupied linker output path was accepted", code: 1)
        } catch MobileProjectBuildError.invalid(let message) {
            try require(message.contains("Link output path is already occupied"), "explain output path collision")
        }
        try require(obstructedEngine.linkArguments.isEmpty, "reject output collision before entering native LLD")

        // Simulate process termination: persist a running stage and native
        // diagnostics without executing any completion/cleanup handler.
        let interruptedRoot = root.appendingPathComponent("Interrupted")
        let interruptedWork = interruptedRoot.appendingPathComponent("HelloApp-fixture")
        try fm.createDirectory(at: interruptedWork.appendingPathComponent("HelloApp"), withIntermediateDirectories: true)
        try Data("Building HelloApp\nCompiling HelloApp\n".utf8).write(to: interruptedWork.appendingPathComponent("build.log"))
        try MobileBuildLogRecovery.checkpoint(in: interruptedWork, stage: "Compiling HelloApp (Swift)")
        try Data((String(repeating: "x", count: 100_000) + "\nLast native diagnostic\n").utf8)
            .write(to: interruptedWork.appendingPathComponent("HelloApp/swift.stderr"))
        let recovered = try MobileBuildLogRecovery.latest(in: interruptedRoot)
        try require(recovered?.wasInterrupted == true, "unfinished build is detected after restart")
        try require(recovered?.summary.contains("Compiling HelloApp") == true, "recover active stage")
        try require(recovered?.preview.contains("Last native diagnostic") == true, "recover stderr written before termination")
        try require((recovered?.preview.utf8.count ?? Int.max) < 66_000, "preview is bounded")
        let report = try String(contentsOf: recovered!.reportURL, encoding: .utf8)
        try require(report.contains("Compiling HelloApp") && report.contains(String(repeating: "x", count: 100_000)), "share complete saved diagnostics")
        let recoveredAgain = try MobileBuildLogRecovery.latest(in: interruptedRoot)
        try require(recoveredAgain?.preview == recovered?.preview, "recovery can be repeated without deleting original logs")
        let olderWork = interruptedRoot.appendingPathComponent("OlderApp-fixture")
        try fm.createDirectory(at: olderWork, withIntermediateDirectories: true)
        let olderLog = olderWork.appendingPathComponent("build.log")
        try Data("Building OlderApp\nSUCCESS: OlderApp.ipa\n".utf8).write(to: olderLog)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: olderLog.path)
        let latest = try MobileBuildLogRecovery.latest(in: interruptedRoot)
        try require(latest?.reportURL == recovered?.reportURL, "select latest build log, ignoring recovery report timestamps")
        let absent = try MobileBuildLogRecovery.latest(in: root.appendingPathComponent("NoBuilds"))
        try require(absent == nil, "first launch without builds is harmless")
        try fm.removeItem(at: interruptedWork.appendingPathComponent("build-state.json"))
        let legacy = try MobileBuildLogRecovery.latest(in: interruptedRoot)
        try require(legacy?.wasInterrupted == true, "recover logs from older app versions without checkpoints")
        try MobileBuildLogRecovery.checkpoint(in: interruptedWork, stage: "Compiling HelloApp", status: .cancelled)
        let cancelled = try MobileBuildLogRecovery.latest(in: interruptedRoot)
        try require(cancelled?.wasInterrupted == false, "cancellation is not reported as a crash")

        // Empty canonical archive: fall back to the newest versioned device
        // runtime (numeric version order), never the host/simulator archive.
        try Data().write(to: runtime)
        let olderRuntime = try runtimeArchive("usr/lib/clang/9/lib/darwin/libclang_rt.ios.a")
        let newerRuntime = try runtimeArchive("usr/lib/clang/20/lib/darwin/libclang_rt.ios.a")
        _ = try runtimeArchive("usr/lib/swift/clang/lib/darwin/libclang_rt.osx.a")
        _ = try runtimeArchive("usr/lib/swift/clang/lib/darwin/libclang_rt.iossim.a")
        let fallbackEngine = RecordingCompiler()
        _ = try MobileProjectBuilder.build(project: project, toolchain: toolchain, engine: fallbackEngine,
            outputDirectory: root.appendingPathComponent("Fallback"))
        try require(fallbackEngine.linkArguments.contains(newerRuntime.path), "discover newest versioned iOS runtime")
        try require(!fallbackEngine.linkArguments.contains(olderRuntime.path), "ignore older fallback runtime")
        try require(!fallbackEngine.linkArguments.contains { $0.hasSuffix("libclang_rt.osx.a") || $0.hasSuffix("libclang_rt.iossim.a") }, "reject host and simulator runtimes")

        try fm.removeItem(at: olderRuntime)
        try fm.removeItem(at: newerRuntime)
        let missingEngine = RecordingCompiler()
        do {
            _ = try MobileProjectBuilder.build(project: project, toolchain: toolchain, engine: missingEngine,
                outputDirectory: root.appendingPathComponent("MissingRuntime"))
            throw NSError(domain: "Missing device runtime was accepted", code: 1)
        } catch MobileProjectBuildError.invalid(let message) {
            try require(message.contains("libclang_rt.ios.a"), "actionable missing runtime error")
        }
        try require(missingEngine.modules.isEmpty && missingEngine.linkArguments.isEmpty, "preflight runtime before expensive compilation")
        _ = try runtimeArchive("usr/lib/swift/clang/lib/darwin/libclang_rt.ios.a")

        engine.failModule = "Greeting"
        let failureRoot = root.appendingPathComponent("Failure")
        do {
            _ = try MobileProjectBuilder.build(project: project, toolchain: toolchain, engine: engine, outputDirectory: failureRoot)
            throw MobileProjectBuildError.invalid("TEST FAILED: build succeeded after compiler error")
        } catch MobileProjectBuildError.failed { }
        let failedFiles = fm.enumerator(at: failureRoot, includingPropertiesForKeys: nil)!.allObjects as! [URL]
        try require(!failedFiles.contains { $0.pathExtension == "ipa" }, "failure must not export an IPA")
        try require(failedFiles.contains { $0.lastPathComponent == "build.log" }, "failure log preserved")
        let recoveredFailure = try MobileBuildLogRecovery.latest(in: failureRoot)
        try require(recoveredFailure?.wasInterrupted == false && recoveredFailure?.summary.contains("failed") == true,
            "handled compiler failure does not trigger interrupted-build popup")

        var manifest = try MobileAppManifest.load(from: project.root)
        manifest.targets[0].dependencies = ["HelloApp"]
        do {
            _ = try manifest.orderedTargets()
            throw NSError(domain: "Cycle was not rejected", code: 1)
        } catch MobileProjectBuildError.invalid { }

        let executable = linkedExecutable
        for badPath in ["../escape", "/absolute", "Info.plist", "HelloApp"] {
            do {
                try MobileIPAPackager.packageUnsignedIPA(executableURL: executable,
                    configuration: MobileIPAConfiguration(productName: "Test", executableName: "HelloApp", bundleIdentifier: "com.example.test", displayName: "Test"),
                    additionalFiles: [MobileIPAFile(sourceURL: executable, relativePath: badPath)],
                    outputURL: root.appendingPathComponent("bad.ipa"))
                throw NSError(domain: "Invalid IPA path was accepted", code: 1)
            } catch MobileIPAPackager.PackagerError.invalidArchivePath { }
        }
        print("PASS: dependency order, multi-file jobs, iOS runtime linkage/discovery/preflight, IPA output, failure handling, cycles and archive paths")
    }
}


private func manifestGeneratorChecks(in root: URL) throws {
    let fm = FileManager.default
    let sources = root.appendingPathComponent("Sources/DemoApp", isDirectory: true)
    let tests = root.appendingPathComponent("UnitTests", isDirectory: true)
    try fm.createDirectory(at: sources, withIntermediateDirectories: true)
    try fm.createDirectory(at: tests, withIntermediateDirectories: true)

    let appSource = sources.appendingPathComponent("DemoApp.swift")
    let viewSource = sources.appendingPathComponent("ContentView.swift")
    let packageManifest = root.appendingPathComponent("Package.swift")
    let testSource = tests.appendingPathComponent("DemoAppTests.swift")
    try """
    import SwiftUI
    @main
    struct DemoApp: App {
        var body: some Scene { WindowGroup { Text("Demo") } }
    }
    """.write(to: appSource, atomically: true, encoding: .utf8)
    try "import SwiftUI\nstruct ContentView: View { var body: some View { Text(\"Hello\") } }\n"
        .write(to: viewSource, atomically: true, encoding: .utf8)
    try "import PackageDescription\nlet package = Package(name: \"Demo\")\n"
        .write(to: packageManifest, atomically: true, encoding: .utf8)
    try """
    import XCTest
    @main
    struct TestEntryPoint {}
    """.write(to: testSource, atomically: true, encoding: .utf8)

    let discovery = try MobileAppManifestGenerator.discover(in: root)
    try require(discovery.swiftSources.count == 2, "ignore Package.swift and test directories")
    try require(discovery.entryPoints.count == 1, "discover a single SwiftUI app entry point")
    try require(discovery.entryPoints.first?.typeName == "DemoApp", "infer the @main app type")
    try require(discovery.entryPoints.first?.parseAsLibrary == true, "@main apps require library parsing")
    try require(discovery.frameworks.contains("SwiftUI"), "detect SwiftUI framework imports")

    let resourcesDirectory = root.appendingPathComponent("Resources", isDirectory: true)
    try fm.createDirectory(at: resourcesDirectory, withIntermediateDirectories: true)
    try "resource".write(
        to: resourcesDirectory.appendingPathComponent("Info.txt"),
        atomically: true,
        encoding: .utf8
    )
    try """
    version: 1
    bundleID: com.example.yamlapp
    resources:
    - Resources/Info.txt
    """.write(
        to: root.appendingPathComponent("xtool.yml"),
        atomically: true,
        encoding: .utf8
    )

    let generatedURL = try MobileAppManifestGenerator.createIfMissing(in: root)
    try require(generatedURL?.lastPathComponent == MobileAppManifest.filename, "write a generated manifest")
    let manifest = try MobileAppManifest.load(from: root)
    try require(manifest.executableTarget == "DemoApp", "use the inferred app target")
    try require(manifest.bundleIdentifier == "com.example.yamlapp", "reuse bundle ID from standard xtool.yml")
    try require(
        manifest.resources?.first?.path == "Resources/Info.txt" &&
        manifest.resources?.first?.destination == "Info.txt",
        "carry resource declarations from xtool.yml into the mobile manifest"
    )
    try require(manifest.targets.count == 1 && manifest.targets[0].parseAsLibrary == true, "generate one @main executable target")
    try require(manifest.targets[0].sources.contains("Sources/DemoApp/DemoApp.swift"), "include the app entry point")
    try require(manifest.targets[0].sources.contains("Sources/DemoApp/ContentView.swift"), "include supporting app sources")
    try require(!manifest.targets[0].sources.contains("Package.swift"), "never compile the SwiftPM manifest as app source")
    try require(!manifest.targets[0].sources.contains("UnitTests/DemoAppTests.swift"), "never include test sources in the app target")
    try require(!manifest.bundleIdentifier.contains("_"), "generated bundle identifier uses valid separators")
    var versionedManifest = try MobileAppManifest.load(from: root)
    versionedManifest.shortVersion = "3.4.5"
    versionedManifest.buildVersion = "27"
    let versionEncoder = JSONEncoder()
    try versionEncoder.encode(versionedManifest).write(
        to: root.appendingPathComponent(MobileAppManifest.filename),
        options: .atomic
    )
    _ = try MobileAppManifestGenerator.create(
        in: root,
        discovery: discovery,
        configuration: MobileAppManifestGenerator.Configuration(
            entryPointPath: "Sources/DemoApp/DemoApp.swift",
            appName: "Demo",
            bundleIdentifier: "com.example.demo",
            deploymentTarget: "16.0",
            targetName: "DemoApp"
        ),
        overwriteExisting: true
    )
    let editedManifest = try MobileAppManifest.load(from: root)
    try require(editedManifest.shortVersion == "3.4.5" && editedManifest.buildVersion == "27",
        "editing project configuration preserves the saved app version and build number")
    let secondGeneration = try MobileAppManifestGenerator.createIfMissing(in: root)
    try require(secondGeneration == nil, "do not overwrite an existing manifest")

    let multipleRoot = root.appendingPathComponent("MultipleApps", isDirectory: true)
    let multipleSources = multipleRoot.appendingPathComponent("Sources", isDirectory: true)
    try fm.createDirectory(at: multipleSources, withIntermediateDirectories: true)
    try "import SwiftUI\n@main struct FirstApp: App { var body: some Scene { WindowGroup { Text(\"1\") } } }\n"
        .write(to: multipleSources.appendingPathComponent("FirstApp.swift"), atomically: true, encoding: .utf8)
    try "import SwiftUI\n@main struct SecondApp: App { var body: some Scene { WindowGroup { Text(\"2\") } } }\n"
        .write(to: multipleSources.appendingPathComponent("SecondApp.swift"), atomically: true, encoding: .utf8)
    let multipleDiscovery = try MobileAppManifestGenerator.discover(in: multipleRoot)
    try require(multipleDiscovery.entryPoints.count == 2, "discover both app entry points")
    let multipleManifestURL = try MobileAppManifestGenerator.createIfMissing(in: multipleRoot)
    try require(multipleManifestURL?.lastPathComponent == MobileAppManifest.filename,
        "generate configuration automatically when multiple app entry points exist")
    let multipleManifest = try MobileAppManifest.load(from: multipleRoot)
    try require(multipleManifest.executableTarget == "FirstApp",
        "choose the first discovered app target as a deterministic default")

    let topLevelRoot = root.appendingPathComponent("TopLevelApp", isDirectory: true)
    try fm.createDirectory(at: topLevelRoot, withIntermediateDirectories: true)
    try "print(\"Hello from main\")\n"
        .write(to: topLevelRoot.appendingPathComponent("main.swift"), atomically: true, encoding: .utf8)
    let topLevelDiscovery = try MobileAppManifestGenerator.discover(in: topLevelRoot)
    try require(topLevelDiscovery.entryPoints.first?.parseAsLibrary == false, "main.swift retains top-level entry-point semantics")
    _ = try MobileAppManifestGenerator.createIfMissing(in: topLevelRoot)
    let topLevelManifest = try MobileAppManifest.load(from: topLevelRoot)
    try require(topLevelManifest.targets.first?.parseAsLibrary == false, "write top-level parsing mode into the generated manifest")

    let noEntryRoot = root.appendingPathComponent("NoEntryPoint", isDirectory: true)
    try fm.createDirectory(at: noEntryRoot, withIntermediateDirectories: true)
    try "import SwiftUI\nstruct ContentView: View { var body: some View { Text(\"No App\") } }\n"
        .write(to: noEntryRoot.appendingPathComponent("ContentView.swift"), atomically: true, encoding: .utf8)
    let wrappedURL = try MobileAppManifestGenerator.createIfMissing(in: noEntryRoot, appName: "No Entry Project")
    try require(wrappedURL?.lastPathComponent == MobileAppManifest.filename, "generate a manifest for a SwiftUI root view without @main")
    let wrappedManifest = try MobileAppManifest.load(from: noEntryRoot)
    try require(
        wrappedManifest.targets.first?.sources.contains("XToolGenerated/XToolGeneratedApp.swift") == true,
        "generate a small @main wrapper around the detected root view"
    )
    try require(wrappedManifest.name == "No_Entry_Project", "use the supplied saved project name in the manifest")
    let generatedApp = try String(
        contentsOf: noEntryRoot.appendingPathComponent("XToolGenerated/XToolGeneratedApp.swift"),
        encoding: .utf8
    )
    try require(generatedApp.contains("ContentView()"), "launch the detected root SwiftUI view")

    let invalidEntryRoot = root.appendingPathComponent("InvalidManualEntry", isDirectory: true)
    try fm.createDirectory(at: invalidEntryRoot, withIntermediateDirectories: true)
    try "struct Utilities { static func value() -> Int { 1 } }\n"
        .write(to: invalidEntryRoot.appendingPathComponent("Utilities.swift"), atomically: true, encoding: .utf8)
    do {
        _ = try MobileAppManifestGenerator.create(
            in: invalidEntryRoot,
            discovery: try MobileAppManifestGenerator.discover(in: invalidEntryRoot),
            configuration: MobileAppManifestGenerator.Configuration(
                entryPointPath: "Utilities.swift",
                appName: "InvalidApp",
                bundleIdentifier: "com.example.invalidapp",
                deploymentTarget: "16.0",
                targetName: "InvalidApp"
            )
        )
        throw NSError(domain: "TEST FAILED: non-launchable Swift source was accepted as an app entry point", code: 1)
    } catch MobileAppManifestGenerator.GenerationError.noAppEntryPoint { }

    let manualViewRoot = root.appendingPathComponent("ManualRootView", isDirectory: true)
    try fm.createDirectory(at: manualViewRoot, withIntermediateDirectories: true)
    try "import SwiftUI\nstruct DashboardView: View { var body: some View { Text(\"Dashboard\") } }\n"
        .write(to: manualViewRoot.appendingPathComponent("DashboardView.swift"), atomically: true, encoding: .utf8)
    let manualViewDiscovery = try MobileAppManifestGenerator.discover(in: manualViewRoot)
    let manualViewManifestURL = try MobileAppManifestGenerator.create(
        in: manualViewRoot,
        discovery: manualViewDiscovery,
        configuration: MobileAppManifestGenerator.Configuration(
            entryPointPath: "DashboardView.swift",
            appName: "Manual Root",
            bundleIdentifier: "com.example.manualroot",
            deploymentTarget: "16.0",
            targetName: "DashboardView"
        )
    )
    let manualViewManifest = try MobileAppManifest.load(from: manualViewManifestURL)
    try require(
        manualViewManifest.executableTarget == "XToolGeneratedApp",
        "generate a wrapper around a manually selected root SwiftUI view"
    )
    let manualViewWrapper = try String(
        contentsOf: manualViewRoot.appendingPathComponent("XToolGenerated/XToolGeneratedApp.swift"),
        encoding: .utf8
    )
    try require(manualViewWrapper.contains("DashboardView()"), "launch the manually selected root view")

    let manualRoot = root.appendingPathComponent("ManualEntry", isDirectory: true)
    try fm.createDirectory(at: manualRoot, withIntermediateDirectories: true)
    try "import SwiftUI\n@main struct ManualApp: App { var body: some Scene { WindowGroup { Text(\"Manual\") } } }\n"
        .write(to: manualRoot.appendingPathComponent("ManualApp.swift"), atomically: true, encoding: .utf8)
    let manualDiscovery = try MobileAppManifestGenerator.discover(in: manualRoot)
    let manualConfigurationURL = try MobileAppManifestGenerator.create(
        in: manualRoot,
        discovery: manualDiscovery,
        configuration: MobileAppManifestGenerator.Configuration(
            entryPointPath: "ManualApp.swift",
            appName: "ManualApp",
            bundleIdentifier: "com.example.manualapp",
            deploymentTarget: "16.0",
            targetName: "ManualApp"
        )
    )
    let manualManifest = try MobileAppManifest.load(from: manualConfigurationURL)
    try require(manualManifest.executableTarget == "ManualApp", "allow explicitly configured app entry points")
    try require(manualManifest.targets.first?.parseAsLibrary == true, "@main app entry points use library parsing")

    print("PASS: smart manifest generation, root-view wrapping, entry-point validation, filtering and top-level parsing")
    let noSourceRoot = root.appendingPathComponent("NoSourceProject", isDirectory: true)
    try fm.createDirectory(at: noSourceRoot, withIntermediateDirectories: true)
    try "version: 1\\nbundleID: com.example.nosource\\n".write(
        to: noSourceRoot.appendingPathComponent("xtool.yml"),
        atomically: true,
        encoding: .utf8
    )
    let noSourceManifestURL = try MobileAppManifestGenerator.createIfMissing(
        in: noSourceRoot,
        appName: "No Source Project"
    )
    try require(
        noSourceManifestURL?.lastPathComponent == MobileAppManifest.filename,
        "generate a configuration even when a repository has no Swift source files"
    )
    let noSourceManifest = try MobileAppManifest.load(from: noSourceRoot)
    try require(
        noSourceManifest.bundleIdentifier == "com.example.nosource",
        "automatically use bundleID from xtool.yml even without Swift sources"
    )
    try require(
        noSourceManifest.targets.first?.sources.contains("XToolGenerated/XToolGeneratedApp.swift") == true,
        "generate a placeholder app entry point for an empty source project"
    )

    let helperOnlyRoot = root.appendingPathComponent("HelperOnlyProject", isDirectory: true)
    let helperSources = helperOnlyRoot.appendingPathComponent("Sources", isDirectory: true)
    try fm.createDirectory(at: helperSources, withIntermediateDirectories: true)
    try "struct Helper { let value = 1 }\n".write(
        to: helperSources.appendingPathComponent("Helper.swift"),
        atomically: true,
        encoding: .utf8
    )
    let helperManifestURL = try MobileAppManifestGenerator.createIfMissing(in: helperOnlyRoot)
    try require(helperManifestURL != nil, "generate a configuration when Swift files have no app entry point or root View")
    try require(
        FileManager.default.fileExists(
            atPath: helperOnlyRoot.appendingPathComponent("XToolGenerated/XToolGeneratedApp.swift").path
        ),
        "create a minimal generated app wrapper for helper-only Swift projects"
    )

}


private func workspaceChecks(in root: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    func rejects(_ message: String, _ action: () throws -> Void) throws {
        do { try action() } catch { return }
        throw NSError(domain: "TEST FAILED: " + message, code: 1)
    }

    let sourceOnlyRoot = root.appendingPathComponent("SourceOnly", isDirectory: true)
    let sourceOnlyDirectory = sourceOnlyRoot.appendingPathComponent("Sources", isDirectory: true)
    try fm.createDirectory(at: sourceOnlyDirectory, withIntermediateDirectories: true)
    try "import SwiftUI\n@main struct SourceOnlyApp: App { var body: some Scene { WindowGroup { Text(\"Hello\") } } }\n"
        .write(
            to: sourceOnlyDirectory.appendingPathComponent("SourceOnlyApp.swift"),
            atomically: true,
            encoding: .utf8
        )
    try MobileProject(root: sourceOnlyRoot).validate()

    let emptyProjectRoot = root.appendingPathComponent("EmptyProject", isDirectory: true)
    try fm.createDirectory(at: emptyProjectRoot, withIntermediateDirectories: true)
    do {
        try MobileProject(root: emptyProjectRoot).validate()
        throw NSError(domain: "TEST FAILED: empty folder was accepted as a project", code: 1)
    } catch MobileBuildBackendError.backendUnavailable { }

    let xtoolProjectRoot = root.appendingPathComponent("ExistingXToolProject", isDirectory: true)
    try fm.createDirectory(at: xtoolProjectRoot, withIntermediateDirectories: true)
    try "name: ExistingProject\n".write(
        to: xtoolProjectRoot.appendingPathComponent("xtool.yml"),
        atomically: true,
        encoding: .utf8
    )
    try MobileProject(root: xtoolProjectRoot).validate()

    let mixedLanguageRoot = root.appendingPathComponent("MixedLanguageProject", isDirectory: true)
    let mixedSources = mixedLanguageRoot.appendingPathComponent("Sources", isDirectory: true)
    try fm.createDirectory(at: mixedSources, withIntermediateDirectories: true)
    try "int main(void) { return 0; }\n".write(
        to: mixedSources.appendingPathComponent("main.c"),
        atomically: true,
        encoding: .utf8
    )
    try MobileProject(root: mixedLanguageRoot).validate()

    try swiftShimChecks(in: root.appendingPathComponent("shim-tests"))
    let endpoint = try MobileConnectionSettings.codexEndpoint("  https://host.example:8443/codex  ")
    try require(endpoint.scheme == "wss" && endpoint.port == 8443 && endpoint.path == "/codex", "pasted HTTPS proxy address normalizes to secure WebSocket")
    for address in ["", "https://chatgpt.com", "ws://192.168.1.5:4500", "wss://user:password@host.example", "wss://host.example?token=secret"] {
        try rejects("invalid connection address accepted") { _ = try MobileConnectionSettings.codexEndpoint(address) }
    }
    let loopback = try MobileConnectionSettings.codexEndpoint("ws://127.0.0.1:4500")
    try require(loopback.scheme == "ws", "localhost development transport remains supported")
    try require(MobileConnectionSettings.githubFailure(status: 401).contains("token"), "credential rejection has actionable guidance")
    try require(MobileConnectionSettings.githubFailure(status: 403, rateLimited: true).contains("limit"), "rate limit differs from permission failure")
    let file = try MobileWorkspaceTools.create("Sources/a.swift", directory: false, in: root)
    try "before".write(to: file, atomically: true, encoding: .utf8)
    for path in ["../escape", "/escape", "Sources/../../escape", ".xtool/chat.json", "a//b"] {
        try rejects("unsafe path accepted") { _ = try MobileWorkspaceTools.destination(path, in: root) }
    }
    try fm.createSymbolicLink(at: root.appendingPathComponent("outside"), withDestinationURL: root.deletingLastPathComponent())
    try rejects("symlink escape accepted") { _ = try MobileWorkspaceTools.create("outside/escape.swift", directory: false, in: root) }
    try require(!fm.fileExists(atPath: root.deletingLastPathComponent().appendingPathComponent("escape.swift").path), "rejected link must not create outside file")
    try fm.createSymbolicLink(atPath: root.appendingPathComponent("dangling").path, withDestinationPath: "../missing-directory")
    try rejects("dangling parent accepted") { _ = try MobileWorkspaceTools.create("dangling/new.swift", directory: false, in: root) }
    try fm.createSymbolicLink(atPath: root.appendingPathComponent("alias.swift").path, withDestinationPath: "Sources/a.swift")
    try rejects("symlink leaf accepted") { _ = try MobileWorkspaceTools.destination("alias.swift", in: root) }
    let nested = try MobileWorkspaceTools.create("New/Nested/file.swift", directory: false, in: root)
    try require(fm.fileExists(atPath: nested.path), "ordinary nonexistent parents remain supported")
    try rejects("stale batch changed files") {
        _ = try MobileWorkspaceTools.apply([.init(path: "new.swift", content: "new"), .init(path: "Sources/a.swift", content: "after")], expected: ["Sources/a.swift": "stale"], in: root)
    }
    try require(!fm.fileExists(atPath: root.appendingPathComponent("new.swift").path), "batch preflight is atomic")
    try rejects("unseen existing file accepted") {
        _ = try MobileWorkspaceTools.apply([.init(path: "Sources/a.swift", content: nil)], expected: [:], in: root)
    }
    let batch = try MobileWorkspaceTools.apply([.init(path: "Sources/a.swift", content: "after"), .init(path: "new.swift", content: "new")], expected: ["Sources/a.swift": "before"], in: root)
    try "user edit".write(to: file, atomically: true, encoding: .utf8)
    try rejects("undo overwrote a subsequent user edit") { try MobileWorkspaceTools.undo(batch, in: root) }
    try "after".write(to: file, atomically: true, encoding: .utf8)
    try MobileWorkspaceTools.undo(batch, in: root)
    let restored = try String(contentsOf: file, encoding: .utf8)
    try require(restored == "before" && !fm.fileExists(atPath: root.appendingPathComponent("new.swift").path), "undo restores updates and removes creations")
    let deletion = try MobileWorkspaceTools.apply([.init(path: "Sources/a.swift", content: nil)], expected: ["Sources/a.swift": "before"], in: root)
    try MobileWorkspaceTools.undo(deletion, in: root)
    let renamed = try MobileWorkspaceTools.rename("Sources/a.swift", to: "Sources/b.swift", in: root)
    let trash = try MobileWorkspaceTools.trash("Sources/b.swift", in: root)
    try require(!fm.fileExists(atPath: renamed.path) && fm.fileExists(atPath: trash.path), "trash preserves original")
    let diagnostics = MobileSourceDiagnostic.parse("/some path/File.swift:12:3: error: missing value\nnoise\nFile.swift:2:1: warning: unused")
    try require(diagnostics.count == 2 && diagnostics[0].line == 12 && diagnostics[0].path == "/some path/File.swift", "parse diagnostics with spaces")
    let cache = try MobileModuleCache.directory(in: root, identity: "compiler-a/sdk-a")
    try require(fm.fileExists(atPath: cache.path), "cache directory exists on return")
    try Data().write(to: cache.appendingPathComponent("sentinel"))
    let reused = try MobileModuleCache.directory(in: root, identity: "compiler-a/sdk-a")
    let changed = try MobileModuleCache.directory(in: root, identity: "compiler-b/sdk-a")
    try require(cache == reused, "same identity must return the same directory URL: \(cache.absoluteString) vs \(reused.absoluteString)")
    try require(cache.path != changed.path, "compiler change must select a different cache path")
    try require(fm.fileExists(atPath: reused.appendingPathComponent("sentinel").path), "cache reuse must preserve compiled modules")
    let stamp = cache.deletingLastPathComponent().appendingPathComponent("identity.txt")
    try "invalid identity".write(to: stamp, atomically: true, encoding: .utf8)
    let repaired = try MobileModuleCache.directory(in: root, identity: "compiler-a/sdk-a")
    try require(repaired == cache && !fm.fileExists(atPath: repaired.appendingPathComponent("sentinel").path), "identity mismatch must discard stale modules")
    try MobileModuleCache.clear(in: root)
    try require(!fm.fileExists(atPath: cache.path), "cache clearing")
    print("PASS: workspace paths, stale-edit preflight, edit undo, trash, diagnostics and cache identity")
}



private func swiftShimChecks(in root: URL) throws {
    let fm = FileManager.default
    let sdk = root.appendingPathComponent("sdk")
    let resources = root.appendingPathComponent("resources")
    let sdkShims = sdk.appendingPathComponent("usr/lib/swift/shims")
    let toolShims = resources.appendingPathComponent("shims")
    for directory in [sdkShims, toolShims] {
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    let broken = sdkShims.appendingPathComponent("Visibility.h")
    let donor = toolShims.appendingPathComponent("Visibility.h")
    let valid = Data("#define SWIFT_RUNTIME_STDLIB_API extern\n".utf8)
    let canary = Data("NULLcanary".utf8) + Data(repeating: 0, count: 10800)
    try canary.write(to: broken)
    try valid.write(to: donor)
    try PreparedToolchain.repairSwiftShimHeaders(sdk: sdk, resources: resources)
    let repaired = try Data(contentsOf: broken)
    try require(repaired == valid, "canary header restored from selected toolchain")
    try PreparedToolchain.repairSwiftShimHeaders(sdk: sdk, resources: resources)
    try canary.write(to: broken)
    try canary.write(to: donor)
    do {
        try PreparedToolchain.repairSwiftShimHeaders(sdk: sdk, resources: resources)
        throw NSError(domain: "Invalid donor accepted", code: 1)
    } catch MobileBuildBackendError.toolchainInvalid(let message) {
        try require(message.contains("Visibility.h"), "invalid shim diagnostic names the failed header")
    }
    let unchanged = try Data(contentsOf: broken)
    try require(unchanged == canary, "failed repair leaves original unchanged")
    print("PASS: Swift shim canary repair, repeat validation and invalid donor rejection")
}
