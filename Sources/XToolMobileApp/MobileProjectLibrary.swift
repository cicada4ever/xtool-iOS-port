import Foundation
import XToolMobileCore

enum SavedProjectSource: String, Codable, Sendable {
    case github
    case files
}

struct SavedMobileProject: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var description: String
    var source: SavedProjectSource
    var sourceRootPath: String
    var containerPath: String
    var repository: String?
    var branch: String?
    var primaryIconPath: String?
    var darkIconPath: String?
    var tintedIconPath: String?
    var createdAt: Date
    var lastOpenedAt: Date

    var sourceRoot: URL {
        URL(fileURLWithPath: sourceRootPath, isDirectory: true)
    }

    var containerURL: URL {
        URL(fileURLWithPath: containerPath, isDirectory: true)
    }

    var buildsURL: URL {
        containerURL.appendingPathComponent("Builds", isDirectory: true)
    }
}

struct ProjectCreationDraft {
    var name: String
    var description: String
    var source: SavedProjectSource
    var iconData: Data?
}

enum MobileProjectIconSlot {
    case primary
    case dark
    case tinted

    var folderName: String {
        switch self {
        case .primary: "Primary"
        case .dark: "Dark"
        case .tinted: "Tinted"
        }
    }

    var prefix: String {
        switch self {
        case .primary: ""
        case .dark: "Dark"
        case .tinted: "Tinted"
        }
    }
}

enum MobileProjectLibraryStore {
    private struct LibraryIndex: Codable {
        var schemaVersion = 1
        var projects: [SavedMobileProject]
    }

    static func load() throws -> [SavedMobileProject] {
        let indexURL = try indexFileURL()
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return [] }
        let index = try JSONDecoder().decode(
            LibraryIndex.self,
            from: Data(contentsOf: indexURL)
        )
        guard index.schemaVersion == 1 else {
            throw MobileProjectBuildError.invalid("Unsupported project library version.")
        }
        return index.projects
            .filter { FileManager.default.fileExists(atPath: $0.sourceRootPath) }
            .sorted { $0.lastOpenedAt > $1.lastOpenedAt }
    }

    static func save(_ projects: [SavedMobileProject]) throws {
        let url = try indexFileURL()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(LibraryIndex(projects: projects)).write(to: url, options: .atomic)
    }

    static func create(
        from sourceURL: URL,
        draft: ProjectCreationDraft,
        repository: String? = nil,
        branch: String? = nil,
        adoptManagedImport: Bool = false
    ) throws -> SavedMobileProject {
        let fileManager = FileManager.default
        let id = UUID()
        let container = try projectsDirectory().appendingPathComponent(
            id.uuidString,
            isDirectory: true
        )
        let source = container.appendingPathComponent("Source", isDirectory: true)
        try fileManager.createDirectory(at: container, withIntermediateDirectories: true)

        do {
            if adoptManagedImport, isInsideProjectsDirectory(sourceURL) {
                try fileManager.moveItem(at: sourceURL, to: source)
            } else {
                try fileManager.copyItem(at: sourceURL, to: source)
            }

            var iconPath: String?
            if let iconData = draft.iconData {
                let iconDirectory = container.appendingPathComponent("Project Assets", isDirectory: true)
                try fileManager.createDirectory(at: iconDirectory, withIntermediateDirectories: true)
                let iconURL = iconDirectory.appendingPathComponent("AppIcon.png")
                try iconData.write(to: iconURL, options: .atomic)
                iconPath = iconURL.path
            }

            let now = Date()
            return SavedMobileProject(
                id: id,
                name: normalizedName(draft.name, fallback: sourceURL.deletingPathExtension().lastPathComponent),
                description: draft.description.trimmingCharacters(in: .whitespacesAndNewlines),
                source: draft.source,
                sourceRootPath: source.path,
                containerPath: container.path,
                repository: repository,
                branch: branch,
                primaryIconPath: iconPath,
                darkIconPath: nil,
                tintedIconPath: nil,
                createdAt: now,
                lastOpenedAt: now
            )
        } catch {
            try? fileManager.removeItem(at: container)
            throw error
        }
    }

    static func iconDirectory(for project: SavedMobileProject, slot: MobileProjectIconSlot) -> URL {
        project.containerURL
            .appendingPathComponent("Icon Variants", isDirectory: true)
            .appendingPathComponent(slot.folderName, isDirectory: true)
    }

    static func setIconPath(
        _ path: String?,
        slot: MobileProjectIconSlot,
        on project: inout SavedMobileProject
    ) {
        switch slot {
        case .primary:
            project.primaryIconPath = path
        case .dark:
            project.darkIconPath = path
        case .tinted:
            project.tintedIconPath = path
        }
    }

    static func update(_ project: SavedMobileProject, in projects: inout [SavedMobileProject]) throws {
        guard let index = projects.firstIndex(where: { $0.id == project.id }) else {
            throw MobileProjectBuildError.invalid("The selected project is no longer in the library.")
        }
        projects[index] = project
        projects.sort { $0.lastOpenedAt > $1.lastOpenedAt }
        try save(projects)
    }

    static func remove(_ project: SavedMobileProject, from projects: inout [SavedMobileProject]) throws {
        try FileManager.default.removeItem(at: project.containerURL)
        projects.removeAll { $0.id == project.id }
        try save(projects)
    }

    static func nextBuildNumber(for project: SavedMobileProject) -> Int {
        let folders = buildFolders(for: project)
        let numbers = folders.compactMap { folder -> Int? in
            let prefix = "Build #"
            guard folder.lastPathComponent.hasPrefix(prefix) else { return nil }
            return Int(folder.lastPathComponent.dropFirst(prefix.count))
        }
        return (numbers.max() ?? 0) + 1
    }

    static func buildFolders(for project: SavedMobileProject) -> [URL] {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: project.buildsURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return items
            .filter { $0.lastPathComponent.hasPrefix("Build #") }
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted {
                buildNumber($0) > buildNumber($1)
            }
    }

    static func storageBytes(for projects: [SavedMobileProject]) -> Int64 {
        projects.reduce(Int64(0)) { total, project in
            total + folderSize(project.containerURL)
        }
    }

    static func clearBuildHistory(for projects: [SavedMobileProject]) throws {
        let fileManager = FileManager.default
        for project in projects {
            if fileManager.fileExists(atPath: project.buildsURL.path) {
                try fileManager.removeItem(at: project.buildsURL)
            }
            try fileManager.createDirectory(
                at: project.buildsURL,
                withIntermediateDirectories: true
            )
        }
    }

    static func clearCompilerCaches(for projects: [SavedMobileProject]) throws {
        for project in projects {
            try MobileModuleCache.clear(in: project.buildsURL)
            let binaryCache = project.sourceRoot.appendingPathComponent(".xtool-mobile-cache", isDirectory: true)
            if FileManager.default.fileExists(atPath: binaryCache.path) {
                try FileManager.default.removeItem(at: binaryCache)
            }
        }
    }

    private static func folderSize(_ root: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    private static func buildNumber(_ url: URL) -> Int {
        Int(url.lastPathComponent.dropFirst("Build #".count)) ?? 0
    }

    private static func normalizedName(_ value: String, fallback: String) -> String {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? fallback : clean
    }

    private static func isInsideProjectsDirectory(_ url: URL) -> Bool {
        guard let projects = try? projectsDirectory() else { return false }
        let root = projects.standardizedFileURL.path + "/"
        return url.standardizedFileURL.path.hasPrefix(root)
    }

    private static func indexFileURL() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return base.appendingPathComponent("XToolProjectLibrary.json")
    }

    private static func projectsDirectory() throws -> URL {
        let documents = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return documents.appendingPathComponent("Projects", isDirectory: true)
    }
}
