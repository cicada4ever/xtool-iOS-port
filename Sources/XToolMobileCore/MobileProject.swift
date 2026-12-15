import Foundation

/// A mobile app graph or SwiftPM source project selected in Files.
public struct MobileProject: Sendable, Hashable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public var name: String {
        root.lastPathComponent
    }

    public var packageManifest: URL {
        root.appendingPathComponent("Package.swift")
    }

    public var xtoolConfiguration: URL {
        root.appendingPathComponent("xtool.yml")
    }

    public var hasXToolConfiguration: Bool {
        FileManager.default.fileExists(atPath: xtoolConfiguration.path) ||
        FileManager.default.fileExists(atPath: root.appendingPathComponent("xtool.yaml").path)
    }

    public func validate(fileManager: FileManager = .default) throws {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw MobileBuildBackendError.backendUnavailable("Selected project folder is unavailable")
        }

        let hasMobileManifest = fileManager.fileExists(
            atPath: root.appendingPathComponent(MobileAppManifest.filename).path
        )
        let hasSwiftPackageManifest = fileManager.fileExists(atPath: packageManifest.path)
        let hasXToolConfiguration = fileManager.fileExists(atPath: xtoolConfiguration.path) ||
            fileManager.fileExists(atPath: root.appendingPathComponent("xtool.yaml").path)

        // Project creation must not be restricted to folders that can already
        // be auto-configured as SwiftUI apps. Existing xtool projects and
        // mixed-language Xcode/SwiftPM source trees are valid imports; build
        // readiness is handled later by project setup.
        if hasMobileManifest || hasSwiftPackageManifest || hasXToolConfiguration {
            return
        }

        let sourceExtensions: Set<String> = [
            "swift", "m", "mm", "c", "cc", "cpp", "cxx", "h", "hh", "hpp", "metal"
        ]
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            throw MobileBuildBackendError.backendUnavailable("The selected project folder could not be read")
        }

        for case let fileURL as URL in enumerator {
            guard sourceExtensions.contains(fileURL.pathExtension.lowercased()) else { continue }
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
            if values?.isRegularFile == true {
                return
            }
        }

        throw MobileBuildBackendError.backendUnavailable(
            "Select a folder containing xtool-mobile.json, xtool.yml, Package.swift, or supported app source files"
        )
    }
}
