import Foundation

/// Discovers a Swift or native app entry point and writes XTool's declarative
/// mobile build manifest. It never evaluates Package.swift or runs project code.
public enum MobileAppManifestGenerator {
    public struct EntryPoint: Identifiable, Hashable, Sendable {
        public let path: String
        public let typeName: String
        public let parseAsLibrary: Bool

        public var id: String { path }
    }

    public struct Discovery: Sendable {
        public let projectName: String
        public let suggestedBundleIdentifier: String
        public let swiftSources: [String]
        public let sourceFiles: [String]
        public let resourcePaths: [String]
        public let infoPlistPath: String?
        public let entryPoints: [EntryPoint]
        public let frameworks: [String]
        public let hasSwiftPackageManifest: Bool
        public let buildWarnings: [String]
    }

    public struct Configuration: Sendable {
        public let entryPointPath: String
        public let appName: String
        public let bundleIdentifier: String
        public let deploymentTarget: String
        public let targetName: String
        public let additionalFrameworks: [String]
        public let resourcePaths: [String]
        public let sourcePaths: [String]
        public let headerSearchPaths: [String]
        public let infoPlistPath: String?

        public init(
            entryPointPath: String,
            appName: String,
            bundleIdentifier: String,
            deploymentTarget: String,
            targetName: String,
            additionalFrameworks: [String] = [],
            resourcePaths: [String] = [],
            sourcePaths: [String] = [],
            headerSearchPaths: [String] = [],
            infoPlistPath: String? = nil
        ) {
            self.entryPointPath = entryPointPath
            self.appName = appName
            self.bundleIdentifier = bundleIdentifier
            self.deploymentTarget = deploymentTarget
            self.targetName = targetName
            self.additionalFrameworks = additionalFrameworks
            self.resourcePaths = resourcePaths
            self.sourcePaths = sourcePaths
            self.headerSearchPaths = headerSearchPaths
            self.infoPlistPath = infoPlistPath
        }
    }

    public enum GenerationError: Error, LocalizedError, Sendable {
        case projectDirectoryUnavailable
        case noSwiftSources
        case noAppEntryPoint
        case entryPointSelectionRequired([String])
        case invalidEntryPoint(String)
        case invalidAppName
        case invalidBundleIdentifier
        case invalidDeploymentTarget

        public var errorDescription: String? {
            switch self {
            case .projectDirectoryUnavailable:
                "The selected project folder could not be read."
            case .noSwiftSources:
                "No supported Swift, C, or Objective-C source files were found. " +
                "Add an app source target before generating the XTool configuration."
            case .noAppEntryPoint:
                "XTool could not identify a launchable app entry point. " +
                "Add an @main App, main.swift file or native main() function, or select the SwiftUI root View during project setup. " +
                "XTool will not generate a placeholder app."
            case .entryPointSelectionRequired(let paths):
                "This repository contains multiple app entry points. " +
                "Choose the app you want to build: " + paths.joined(separator: ", ")
            case .invalidEntryPoint(let path):
                "The selected entry point is not a discovered app entry point: \(path)"
            case .invalidAppName:
                "Use a valid app target name containing letters, numbers, and underscores."
            case .invalidBundleIdentifier:
                "Enter a bundle identifier such as com.example.myapp."
            case .invalidDeploymentTarget:
                "Enter an iOS deployment target of 16.0 or newer, for example 16.0."
            }
        }
    }

    private static let ignoredDirectoryNames: Set<String> = [
        ".git", ".build", ".swiftpm", ".xtool", "xtoolgenerated", "build", "dist",
        "deriveddata", "pods", "carthage", "node_modules", "vendor",
        "vendors", "packages", "frameworks", "test", "tests", "uitests"
    ]

    private static let supportedAppleFrameworks: Set<String> = [
        "AVFoundation", "AVKit", "ActivityKit", "AdSupport", "ARKit",
        "Accelerate", "AppTrackingTransparency", "AuthenticationServices",
        "BackgroundTasks", "Charts", "CloudKit", "Combine", "Contacts",
        "CoreAudio", "CoreBluetooth", "CoreData", "CoreFoundation",
        "CoreGraphics", "CoreHaptics", "CoreImage", "CoreLocation", "CoreMedia",
        "CoreML", "CoreMotion", "CoreNFC", "CoreSpotlight", "CoreTelephony",
        "CoreText", "CoreVideo", "CryptoKit", "DeviceCheck", "EventKit",
        "Foundation", "GameController", "GameKit", "HealthKit", "Intents",
        "LocalAuthentication", "MapKit", "Metal", "MetalKit", "MultipeerConnectivity",
        "NaturalLanguage", "Network", "OSLog", "PDFKit", "Photos", "PhotosUI",
        "QuickLook", "QuartzCore", "SceneKit", "Security", "SpriteKit", "StoreKit",
        "SwiftUI", "UIKit", "UniformTypeIdentifiers", "UserNotifications",
        "Vision", "VisionKit", "WatchConnectivity", "WebKit", "WidgetKit"
    ]

    /// Creates a manifest by detecting a real app entry point or generating
    /// a small App wrapper around a conventional root SwiftUI view.
    /// Returns nil when a manifest already exists.
    @discardableResult
    public static func createIfMissing(in root: URL, appName: String? = nil) throws -> URL? {
        let manifestURL = root.appendingPathComponent(MobileAppManifest.filename)
        guard !FileManager.default.fileExists(atPath: manifestURL.path) else {
            return nil
        }

        let discovery = try discover(in: root)
        guard !discovery.sourceFiles.isEmpty else {
            throw GenerationError.noSwiftSources
        }

        // Multiple launch points require an explicit choice in the setup editor.
        if discovery.entryPoints.count > 1 {
            throw GenerationError.entryPointSelectionRequired(discovery.entryPoints.map(\.path))
        }

        // Prefer an explicit app entry point. If the project only defines a
        // SwiftUI root view, wrap that real view. Never synthesize Text("App").
        let selectedPath: String
        let targetName: String
        if let detected = discovery.entryPoints.first {
            selectedPath = detected.path
            targetName = detected.typeName
        } else if let rootView = try suggestedRootView(in: root, discovery: discovery),
                  let sourcePath = discovery.swiftSources.first(where: { path in
                      guard let source = try? String(
                          contentsOf: root.appendingPathComponent(path),
                          encoding: .utf8
                      ) else { return false }
                      return rootViewName(in: source) == rootView
                  }) {
            selectedPath = sourcePath
            targetName = "XToolGeneratedApp"
        } else {
            throw GenerationError.noAppEntryPoint
        }

        let requestedAppName = appName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedAppName = requestedAppName.isEmpty ? discovery.projectName : requestedAppName
        let xtoolConfiguration = try MobileXToolYAMLConfiguration.load(from: root)

        return try create(
            in: root,
            discovery: discovery,
            configuration: Configuration(
                entryPointPath: selectedPath,
                appName: resolvedAppName,
                bundleIdentifier: xtoolConfiguration?.bundleIdentifier ??
                    Self.suggestedBundleIdentifier(for: resolvedAppName),
                deploymentTarget: "16.0",
                targetName: targetName
            )
        )
    }

    /// Inspects supported source files without executing the project or evaluating its package manifest.
    public static func discover(in root: URL) throws -> Discovery {
        let fileManager = FileManager.default
        let standardizedRoot = root.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: standardizedRoot.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              let enumerator = fileManager.enumerator(
                  at: standardizedRoot,
                  includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
                  options: [.skipsHiddenFiles, .skipsPackageDescendants]
              ) else {
            throw GenerationError.projectDirectoryUnavailable
        }

        var swiftSources: [String] = []
        var sourceFiles: [String] = []
        var infoPlistPath: String?
        var entryPoints: [EntryPoint] = []
        var importedFrameworks = Set<String>()
        let packageManifestURL = standardizedRoot.appendingPathComponent("Package.swift")
        let hasSwiftPackageManifest = fileManager.fileExists(atPath: packageManifestURL.path)
        let rootPrefix = standardizedRoot.path.hasSuffix("/") ? standardizedRoot.path : standardizedRoot.path + "/"

        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if values?.isDirectory == true {
                let lowerName = url.lastPathComponent.lowercased()
                if ignoredDirectoryNames.contains(lowerName) ||
                    lowerName.hasSuffix("tests") ||
                    lowerName.hasSuffix("test") ||
                    ["app", "appex"].contains(url.pathExtension.lowercased()) {
                    enumerator.skipDescendants()
                }
                continue
            }
            let lowerName = url.lastPathComponent.lowercased()
            if values?.isRegularFile == true, lowerName == "info.plist", url.path.hasPrefix(rootPrefix) {
                let relativePlistPath = String(url.standardizedFileURL.path.dropFirst(rootPrefix.count))
                if infoPlistPath == nil || relativePlistPath == "Info.plist" {
                    infoPlistPath = relativePlistPath
                }
            }
            let fileExtension = url.pathExtension.lowercased()
            let supportedSourceExtensions: Set<String> = ["swift", "c", "m", "mm", "cc", "cpp", "cxx"]
            guard values?.isRegularFile == true,
                  supportedSourceExtensions.contains(fileExtension),
                  lowerName != "package.swift",
                  !lowerName.hasSuffix("tests.swift"),
                  !lowerName.hasSuffix("test.swift"),
                  url.path.hasPrefix(rootPrefix) else {
                continue
            }

            let relativePath = String(url.standardizedFileURL.path.dropFirst(rootPrefix.count))
            sourceFiles.append(relativePath)
            if fileExtension == "swift" { swiftSources.append(relativePath) }

            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                  data.count <= 4_000_000,
                  let source = String(data: data, encoding: .utf8) else {
                continue
            }

            if fileExtension == "swift" {
                importedFrameworks.formUnion(importedModules(in: source))
                if containsAppEntryAnnotation(source) {
                    entryPoints.append(
                        EntryPoint(
                            path: relativePath,
                            typeName: inferredTypeName(in: source, fallback: url.deletingPathExtension().lastPathComponent),
                            parseAsLibrary: true
                        )
                    )
                } else if lowerName == "main.swift" {
                    entryPoints.append(
                        EntryPoint(
                            path: relativePath,
                            typeName: sanitizeName(url.deletingPathExtension().lastPathComponent, fallback: "App"),
                            parseAsLibrary: false
                        )
                    )
                }
            } else {
                importedFrameworks.formUnion(importedNativeFrameworks(in: source))
                if containsNativeMainFunction(source) {
                    entryPoints.append(
                        EntryPoint(
                            path: relativePath,
                            typeName: sanitizeName(url.deletingPathExtension().lastPathComponent, fallback: "App"),
                            parseAsLibrary: false
                        )
                    )
                }
            }
        }

        swiftSources.sort()
        sourceFiles.sort()
        if !swiftSources.isEmpty { importedFrameworks.insert("Foundation") }
        if !swiftSources.isEmpty {
            entryPoints = entryPoints.map { entryPoint in
                let ext = URL(fileURLWithPath: entryPoint.path).pathExtension.lowercased()
                guard ["c", "m", "mm", "cc", "cpp", "cxx"].contains(ext) else { return entryPoint }
                return EntryPoint(path: entryPoint.path, typeName: entryPoint.typeName, parseAsLibrary: true)
            }
        }
        let resourcePaths = discoverResources(in: standardizedRoot, fileManager: fileManager)
        let buildWarnings = discoverBuildWarnings(in: standardizedRoot, fileManager: fileManager)
        entryPoints.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }

        let projectName = sanitizeName(standardizedRoot.lastPathComponent, fallback: "MyApp")
        var bundleComponent = projectName.lowercased()
            .replacingOccurrences(of: "_", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if bundleComponent.isEmpty {
            bundleComponent = "myapp"
        } else if let first = bundleComponent.first, first.isNumber || first == "-" {
            bundleComponent = "app-" + bundleComponent
        }
        let bundleIdentifier = "com.example.\(bundleComponent)"

        return Discovery(
            projectName: projectName,
            suggestedBundleIdentifier: bundleIdentifier,
            swiftSources: swiftSources,
            sourceFiles: sourceFiles,
            resourcePaths: resourcePaths,
            infoPlistPath: infoPlistPath,
            entryPoints: entryPoints,
            frameworks: importedFrameworks
                .intersection(supportedAppleFrameworks)
                .sorted(),
            hasSwiftPackageManifest: hasSwiftPackageManifest,
            buildWarnings: buildWarnings
        )
    }

    /// Writes a manifest after the user resolves any ambiguous project metadata.
    @discardableResult
    public static func create(
        in root: URL,
        discovery: Discovery,
        configuration: Configuration,
        overwriteExisting: Bool = false
    ) throws -> URL {
        let resolved = try resolveEntryPoint(
            in: root,
            discovery: discovery,
            configuration: configuration
        )
        let effectiveDiscovery = resolved.discovery
        let entryPoint = resolved.entryPoint
        let requestedAppName = configuration.appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAppName = sanitizeName(requestedAppName, fallback: effectiveDiscovery.projectName)
        let cleanBundleIdentifier = configuration.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTargetName = sanitizeName(resolved.targetName, fallback: entryPoint.typeName)
        let cleanDeploymentTarget = configuration.deploymentTarget.trimmingCharacters(in: .whitespacesAndNewlines)

        try validateTargetName(cleanTargetName)
        try MobileAppManifest.validateBundleIdentifier(cleanBundleIdentifier)
        try validateDeploymentTarget(cleanDeploymentTarget)

        let requestedSourcePaths = configuration.sourcePaths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var sourcePaths = (requestedSourcePaths.isEmpty ? effectiveDiscovery.sourceFiles : requestedSourcePaths)
            .filter { sourcePath in
                !effectiveDiscovery.entryPoints.contains {
                    $0.path == sourcePath && $0.path != entryPoint.path
                }
            }
        if !sourcePaths.contains(entryPoint.path) { sourcePaths.append(entryPoint.path) }
        var target = MobileAppManifest.Target(
            name: cleanTargetName,
            sources: sourcePaths,
            parseAsLibrary: entryPoint.parseAsLibrary
        )
        target.dependencies = []
        let detectedHeaderPaths = sourcePaths
            .filter { ["c", "m", "mm", "cc", "cpp", "cxx"].contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) }
            .map { ($0 as NSString).deletingLastPathComponent }
            .filter { !$0.isEmpty && $0 != "." }
        target.headerSearchPaths = Array(Set(detectedHeaderPaths + configuration.headerSearchPaths)).sorted()

        var manifest = MobileAppManifest(
            name: cleanAppName.isEmpty ? effectiveDiscovery.projectName : cleanAppName,
            bundleIdentifier: cleanBundleIdentifier,
            deploymentTarget: cleanDeploymentTarget,
            executableTarget: cleanTargetName,
            targets: [target]
        )
        let detectedFrameworks = Set(effectiveDiscovery.frameworks)
        let userFrameworks = configuration.additionalFrameworks
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for framework in userFrameworks { try MobileAppManifest.validateName(framework) }
        manifest.frameworks = Array(detectedFrameworks.union(userFrameworks)).sorted()
        let requestedInfoPlistPath = configuration.infoPlistPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let infoPlistPath = requestedInfoPlistPath ?? effectiveDiscovery.infoPlistPath ?? ""
        manifest.infoPlist = infoPlistPath.isEmpty ? nil : infoPlistPath
        let configuredResources = configuration.resourcePaths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let resourcePaths = configuredResources.isEmpty ? effectiveDiscovery.resourcePaths : configuredResources
        manifest.resources = resourcePaths.map { path in
            MobileAppManifest.Resource(path: path, destination: path)
        }
        // Standard xtool.yml metadata is carried into the mobile manifest.
        // Its "version" is the YAML schema version, not the app's marketing version.
        if let xtoolConfiguration = try MobileXToolYAMLConfiguration.load(from: root) {
            if configuredResources.isEmpty, !xtoolConfiguration.resources.isEmpty {
                manifest.resources = xtoolConfiguration.resources.map { path in
                    MobileAppManifest.Resource(
                        path: path,
                        destination: URL(fileURLWithPath: path).lastPathComponent
                    )
                }
            }
        }
        // Editing build settings must not reset the app's persisted version.
        let existingManifestURL = root.appendingPathComponent(MobileAppManifest.filename)
        let existingManifest = (try? Data(contentsOf: existingManifestURL))
            .flatMap { try? JSONDecoder().decode(MobileAppManifest.self, from: $0) }
        manifest.shortVersion = existingManifest?.shortVersion ?? "1.0.0"
        manifest.buildVersion = existingManifest?.buildVersion ?? "1"

        try manifest.validateProjectInputs(in: root)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(manifest)

        let manifestURL = root.appendingPathComponent(MobileAppManifest.filename)
        if FileManager.default.fileExists(atPath: manifestURL.path), !overwriteExisting {
            return manifestURL
        }
        try data.write(to: manifestURL, options: .atomic)
        return manifestURL
    }

    private static func resolveEntryPoint(
        in root: URL,
        discovery: Discovery,
        configuration: Configuration
    ) throws -> (discovery: Discovery, entryPoint: EntryPoint, targetName: String) {
        if configuration.entryPointPath.isEmpty {
            throw GenerationError.noAppEntryPoint
        }
        guard discovery.sourceFiles.contains(configuration.entryPointPath) else {
            throw GenerationError.invalidEntryPoint(configuration.entryPointPath)
        }
        if let detected = discovery.entryPoints.first(where: { $0.path == configuration.entryPointPath }) {
            return (discovery, detected, configuration.targetName)
        }

        let sourceURL = root.appendingPathComponent(configuration.entryPointPath)
        let source = (try? String(contentsOf: sourceURL, encoding: .utf8)) ?? ""
        let fileExtension = sourceURL.pathExtension.lowercased()
        if ["c", "m", "mm", "cc", "cpp", "cxx"].contains(fileExtension),
           containsNativeMainFunction(source) {
            return (
                discovery,
                EntryPoint(
                    path: configuration.entryPointPath,
                    typeName: sanitizeName(configuration.targetName, fallback: "App"),
                    parseAsLibrary: !discovery.swiftSources.isEmpty
                ),
                configuration.targetName
            )
        }
        let isMainFile = sourceURL.lastPathComponent == "main.swift"
        if isMainFile || containsAppEntryAnnotation(source) {
            let inferred = containsAppEntryAnnotation(source)
                ? inferredTypeName(in: source, fallback: configuration.targetName)
                : sanitizeName(configuration.targetName, fallback: "App")
            return (
                discovery,
                EntryPoint(
                    path: configuration.entryPointPath,
                    typeName: inferred,
                    parseAsLibrary: !isMainFile
                ),
                configuration.targetName
            )
        }

        guard let rootView = rootViewName(in: source) else {
            throw GenerationError.noAppEntryPoint
        }
        return try generatedFallbackEntryPoint(
            in: root,
            discovery: discovery,
            rootView: rootView
        )
    }

    private static func generatedFallbackEntryPoint(
        in root: URL,
        discovery: Discovery,
        rootView: String
    ) throws -> (discovery: Discovery, entryPoint: EntryPoint, targetName: String) {
        let generatedPath = "XToolGenerated/XToolGeneratedApp.swift"
        let generatedURL = root.appendingPathComponent(generatedPath)
        try FileManager.default.createDirectory(
            at: generatedURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try generatedWrapper(rootView: rootView).write(
            to: generatedURL,
            atomically: true,
            encoding: .utf8
        )
        let generatedEntry = EntryPoint(
            path: generatedPath,
            typeName: "XToolGeneratedApp",
            parseAsLibrary: true
        )
        let expandedDiscovery = Discovery(
            projectName: discovery.projectName,
            suggestedBundleIdentifier: discovery.suggestedBundleIdentifier,
            swiftSources: discovery.swiftSources + [generatedPath],
            sourceFiles: discovery.sourceFiles + [generatedPath],
            resourcePaths: discovery.resourcePaths,
            infoPlistPath: discovery.infoPlistPath,
            entryPoints: [generatedEntry],
            frameworks: Array(Set(discovery.frameworks + ["Foundation", "SwiftUI"])).sorted(),
            hasSwiftPackageManifest: discovery.hasSwiftPackageManifest,
            buildWarnings: discovery.buildWarnings
        )
        return (expandedDiscovery, generatedEntry, generatedEntry.typeName)
    }

    private static func generatedWrapper(rootView: String) -> String {
        """
        // Generated by XTool to launch the selected SwiftUI root view.
        import SwiftUI

        @main
        struct XToolGeneratedApp: App {
            var body: some Scene {
                WindowGroup {
                    \(rootView)()
                }
            }
        }
        """
    }

    private static func discoverBuildWarnings(in root: URL, fileManager: FileManager) -> [String] {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        var hasAssetCatalog = false
        var hasStoryboardOrXIB = false
        var hasMetalShaders = false
        var hasXcodeProject = false
        for case let url as URL in enumerator {
            let ext = url.pathExtension.lowercased()
            let name = url.lastPathComponent.lowercased()
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            if values?.isDirectory == true {
                if ignoredDirectoryNames.contains(name) || ["app", "appex"].contains(ext) {
                    enumerator.skipDescendants()
                    continue
                }
                if ext == "xcassets" { hasAssetCatalog = true; enumerator.skipDescendants(); continue }
                if ext == "xcodeproj" || ext == "xcworkspace" {
                    hasXcodeProject = true
                    enumerator.skipDescendants()
                    continue
                }
            }
            if ext == "storyboard" || ext == "xib" { hasStoryboardOrXIB = true }
            if ext == "metal" { hasMetalShaders = true }
        }
        var warnings: [String] = []
        if hasXcodeProject {
            warnings.append("An Xcode project or workspace was found. XTool scans its source files but does not import Xcode build settings, build phases, or target graphs; configure the actual app target and dependencies manually.")
        }
        if hasAssetCatalog || hasStoryboardOrXIB {
            warnings.append("Asset catalogs, storyboards, and XIBs need host-side compilation before they can be included. XTool's on-device builder does not compile these project resources.")
        }
        if hasMetalShaders {
            warnings.append("Metal shader source files are detected but are not compiled by XTool's on-device build pipeline. Compile them on a Mac and provide the resulting metallib as a resource.")
        }
        return warnings
    }

    private static func importedNativeFrameworks(in source: String) -> Set<String> {
        let pattern = #"(?m)^\s*#(?:import|include)\s+[<"]([^/>"]+)(?:/[^>"]*)?[>"]"#
        let names = allCaptures(pattern, in: source).map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
        return Set(names.filter { supportedAppleFrameworks.contains($0) })
    }

    private static func containsNativeMainFunction(_ source: String) -> Bool {
        hasMatch(#"(?m)^\s*(?:int|void)\s+main\s*\("#, in: source)
    }

    private static func discoverResources(in root: URL, fileManager: FileManager) -> [String] {
        let resourceDirectoryNames: Set<String> = ["resources", "resource", "assets", "media", "images", "fonts", "data"]
        let sourceExtensions: Set<String> = ["swift", "c", "m", "mm", "cc", "cpp", "cxx", "h", "hh", "hpp"]
        let unsupportedExtensions: Set<String> = ["storyboard", "xib"]
        let ignored = ignoredDirectoryNames.union([".xcassets", "xcassets"])
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        var paths: [String] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if values?.isDirectory == true {
                let directoryName = url.lastPathComponent.lowercased()
                if ignored.contains(directoryName) || directoryName.hasSuffix(".xcassets") ||
                    directoryName.hasSuffix(".appiconset") || directoryName.hasSuffix(".storyboardc") ||
                    ["app", "appex"].contains(url.pathExtension.lowercased()) {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard values?.isRegularFile == true,
                  url.path.hasPrefix(rootPrefix),
                  !sourceExtensions.contains(url.pathExtension.lowercased()),
                  !unsupportedExtensions.contains(url.pathExtension.lowercased()),
                  url.lastPathComponent.lowercased() != "info.plist" else { continue }
            let relative = String(url.standardizedFileURL.path.dropFirst(rootPrefix.count))
            let components = relative.split(separator: "/").map { $0.lowercased() }
            guard components.contains(where: { resourceDirectoryNames.contains($0) }),
                  !components.contains(where: { ignored.contains($0) }) else { continue }
            paths.append(relative)
        }
        return paths.sorted()
    }

    private static func validateTargetName(_ name: String) throws {
        do {
            try MobileAppManifest.validateName(name)
        } catch {
            throw GenerationError.invalidAppName
        }
    }

    private static func validateDeploymentTarget(_ target: String) throws {
        let parts = target.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count),
              parts.allSatisfy({ UInt($0) != nil }),
              (UInt(parts.first ?? "0") ?? 0) >= 16 else {
            throw GenerationError.invalidDeploymentTarget
        }
    }

    public static func suggestedBundleIdentifier(for appName: String) -> String {
        let component = appName.lowercased()
            .replacingOccurrences(of: "_", with: "-")
            .components(separatedBy: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-.").inverted)
            .joined(separator: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-."))

        let safe = component.isEmpty ? "myapp" : component
        return "com.example.\(safe)"
    }

    private static func rootViewName(in source: String) -> String? {
        let pattern = #"(?:struct|class)[ \t]+([A-Za-z_][A-Za-z0-9_]*)(?:<[A-Za-z0-9_, :]+>)?[ \t]*:[^\n{]*\bView\b"#
        return firstCapture(pattern, in: source)
    }

    private static func suggestedRootView(
        in root: URL,
        discovery: Discovery
    ) throws -> String? {
        let pattern = #"(?:struct|class)[ \t]+([A-Za-z_][A-Za-z0-9_]*)(?:<[A-Za-z0-9_, :]+>)?[ \t]*:[^\n{]*\bView\b"#
        let expression = try NSRegularExpression(pattern: pattern)
        var candidates: [(name: String, path: String)] = []

        for path in discovery.swiftSources {
            let url = root.appendingPathComponent(path)
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                  data.count <= 4_000_000,
                  let source = String(data: data, encoding: .utf8) else {
                continue
            }
            let range = NSRange(source.startIndex..., in: source)
            for match in expression.matches(in: source, range: range) {
                guard match.numberOfRanges > 1,
                      let nameRange = Range(match.range(at: 1), in: source) else {
                    continue
                }
                let name = String(source[nameRange])
                guard !name.hasSuffix("Preview"),
                      !name.hasSuffix("Example"),
                      !name.hasSuffix("Demo") else {
                    continue
                }
                candidates.append((name, path))
            }
        }

        let preferredNames = [
            "ContentView", "RootView", "MainView", "HomeView",
            "MainScreen", "HomeScreen", "RootScreen", "AppView"
        ]
        for preferred in preferredNames {
            if candidates.contains(where: { $0.name == preferred }) {
                return preferred
            }
        }

        guard candidates.count == 1 else { return nil }
        return candidates.first?.name
    }

    private static func containsAppEntryAnnotation(_ source: String) -> Bool {
        hasMatch(#"(?m)^\s*@(?:main|UIApplicationMain)\b"#, in: source)
    }

    private static func inferredTypeName(in source: String, fallback: String) -> String {
        guard let annotation = firstMatchRange(#"(?m)^\s*@(?:main|UIApplicationMain)\b"#, in: source) else {
            return sanitizeName(fallback, fallback: "App")
        }
        let suffix = String(source[annotation.upperBound...])
        if let type = firstCapture(
            #"""
            (?sx)^\s*(?:(?:@[A-Za-z_][A-Za-z0-9_.]*(?:\([^)]*\))?)\s*)*
            (?:(?:public|open|final)\s+)*(?:struct|class|enum)\s+
            ([A-Za-z_][A-Za-z0-9_]*)
            """#,
            in: suffix
        ) {
            return sanitizeName(type, fallback: "App")
        }
        return sanitizeName(fallback, fallback: "App")
    }

    private static func importedModules(in source: String) -> Set<String> {
        let pattern = #"(?m)^\s*import\s+(?:(?:class|struct|enum|protocol)\s+)?([A-Za-z_][A-Za-z0-9_]*)"#
        return Set(allCaptures(pattern, in: source))
    }

    private static func sanitizeName(_ value: String, fallback: String) -> String {
        let scalars = value.unicodeScalars.map { scalar -> Character in
            let isAllowed = (scalar.value >= 65 && scalar.value <= 90) ||
                (scalar.value >= 97 && scalar.value <= 122) ||
                (scalar.value >= 48 && scalar.value <= 57) ||
                scalar == "_"
            return isAllowed ? Character(scalar) : "_"
        }
        var result = String(scalars)
        while result.contains("__") {
            result = result.replacingOccurrences(of: "__", with: "_")
        }
        if result.isEmpty { result = fallback }
        if let first = result.first, first.isNumber {
            result = "App_" + result
        }
        return result
    }

    private static func hasMatch(_ pattern: String, in source: String) -> Bool {
        firstMatchRange(pattern, in: source) != nil
    }

    private static func firstMatchRange(_ pattern: String, in source: String) -> Range<String.Index>? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(
                  in: source,
                  range: NSRange(source.startIndex..., in: source)
              ),
              let range = Range(match.range, in: source) else {
            return nil
        }
        return range
    }

    private static func firstCapture(_ pattern: String, in source: String) -> String? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(
                  in: source,
                  range: NSRange(source.startIndex..., in: source)
              ),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: source) else {
            return nil
        }
        return String(source[range])
    }

    private static func allCaptures(_ pattern: String, in source: String) -> [String] {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(source.startIndex..., in: source)
        return expression.matches(in: source, range: range).compactMap { match in
            guard match.numberOfRanges > 1,
                  let capture = Range(match.range(at: 1), in: source) else {
                return nil
            }
            return String(source[capture])
        }
    }
}
