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
    /// Last app version selected for this project, persisted independently of view state.
    var appVersion: String? = nil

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
        let fileManager = FileManager.default
        let primaryURL = try indexFileURL()
        let legacyURL = try legacyIndexFileURL()

        // Prefer the library index stored beside the project folders. This keeps
        // project metadata with the user Documents data rather than relying only
        // on the separate Application Support directory.
        if let projects = try? readIndex(at: primaryURL) {
            return try reconcileWithDisk(projects)
                .sorted { $0.lastOpenedAt > $1.lastOpenedAt }
        }

        // Migrate installations created by earlier XTool versions.
        if let projects = try? readIndex(at: legacyURL) {
            return try reconcileWithDisk(projects)
                .sorted { $0.lastOpenedAt > $1.lastOpenedAt }
        }

        // If an index was lost or damaged, recover projects from per-project
        // manifests without modifying or deleting their source/build contents.
        let recovered = try recoverProjectsFromDisk()
        if !recovered.isEmpty {
            try save(recovered)
        } else if fileManager.fileExists(atPath: primaryURL.path)
                    || fileManager.fileExists(atPath: legacyURL.path) {
            throw MobileProjectBuildError.invalid(
                "The project library index could not be read. Project folders were left untouched."
            )
        }
        return recovered.sorted { $0.lastOpenedAt > $1.lastOpenedAt }
    }

    static func save(_ projects: [SavedMobileProject]) throws {
        let fileManager = FileManager.default
        let directory = try projectsDirectory()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        // A sandbox container's absolute path can change independently of the
        // app's Documents contents. Rebuild project paths from the stable UUID
        // directory whenever it is present.
        let storedProjects = projects.map { project -> SavedMobileProject in
            var stored = project
            let canonicalContainer = directory.appendingPathComponent(
                project.id.uuidString,
                isDirectory: true
            )
            if fileManager.fileExists(atPath: canonicalContainer.path) {
                stored.primaryIconPath = rebaseAssetPath(project.primaryIconPath, from: project.containerURL, to: canonicalContainer)
                stored.darkIconPath = rebaseAssetPath(project.darkIconPath, from: project.containerURL, to: canonicalContainer)
                stored.tintedIconPath = rebaseAssetPath(project.tintedIconPath, from: project.containerURL, to: canonicalContainer)
                stored.containerPath = canonicalContainer.path
                let canonicalSource = canonicalContainer.appendingPathComponent("Source", isDirectory: true)
                if fileManager.fileExists(atPath: canonicalSource.path) {
                    stored.sourceRootPath = canonicalSource.path
                }
            }
            return stored
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        for project in storedProjects {
            try fileManager.createDirectory(at: project.containerURL, withIntermediateDirectories: true)
            try encoder.encode(project).write(to: projectMetadataURL(for: project), options: .atomic)
        }

        let data = try encoder.encode(LibraryIndex(projects: storedProjects))
        let primaryURL = try indexFileURL()
        try fileManager.createDirectory(at: primaryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: primaryURL, options: .atomic)

        // Keep the previous location in sync during the migration window.
        if let legacyURL = try? legacyIndexFileURL() {
            try? fileManager.createDirectory(at: legacyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: legacyURL, options: .atomic)
        }
    }

    private static func reconcileWithDisk(
        _ indexedProjects: [SavedMobileProject]
    ) throws -> [SavedMobileProject] {
        var projectsByID = Dictionary(
            indexedProjects.map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let recovered = try recoverProjectsFromDisk()
        var didRecover = false
        for project in recovered where projectsByID[project.id] == nil {
            projectsByID[project.id] = project
            didRecover = true
        }

        let projects = Array(projectsByID.values)
            .sorted { $0.lastOpenedAt > $1.lastOpenedAt }
        if didRecover {
            try save(projects)
        }
        return projects
    }

    private static func readIndex(at url: URL) throws -> [SavedMobileProject]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let index = try JSONDecoder().decode(
            LibraryIndex.self,
            from: Data(contentsOf: url)
        )
        guard index.schemaVersion == 1 else {
            throw MobileProjectBuildError.invalid("Unsupported project library version.")
        }
        let fileManager = FileManager.default
        let currentProjectsDirectory = try projectsDirectory()
        return index.projects.compactMap { project in
            let canonicalContainer = currentProjectsDirectory.appendingPathComponent(project.id.uuidString, isDirectory: true)
            let hasCanonicalContainer = fileManager.fileExists(atPath: canonicalContainer.path)
            let container = hasCanonicalContainer ? canonicalContainer : project.containerURL
            let source = container.appendingPathComponent("Source", isDirectory: true)

            guard hasCanonicalContainer || fileManager.fileExists(atPath: container.path)
                    || fileManager.fileExists(atPath: project.sourceRootPath) else {
                return nil
            }

            var restored = project
            if hasCanonicalContainer {
                restored.primaryIconPath = rebaseAssetPath(project.primaryIconPath, from: project.containerURL, to: canonicalContainer)
                restored.darkIconPath = rebaseAssetPath(project.darkIconPath, from: project.containerURL, to: canonicalContainer)
                restored.tintedIconPath = rebaseAssetPath(project.tintedIconPath, from: project.containerURL, to: canonicalContainer)
            }
            restored.containerPath = container.path
            if fileManager.fileExists(atPath: source.path) {
                restored.sourceRootPath = source.path
            }
            return restored
        }
    }

    private static func recoverProjectsFromDisk() throws -> [SavedMobileProject] {
        let fileManager = FileManager.default
        let directory = try projectsDirectory()
        guard fileManager.fileExists(atPath: directory.path) else { return [] }

        let folders = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        )

        var recovered: [SavedMobileProject] = []
        for folder in folders {
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  let id = UUID(uuidString: folder.lastPathComponent) else { continue }

            let metadataURL = folder.appendingPathComponent("Project.json")
            if let data = try? Data(contentsOf: metadataURL),
               var project = try? JSONDecoder().decode(SavedMobileProject.self, from: data),
               project.id == id {
                let previousContainer = project.containerURL
                project.containerPath = folder.path
                project.primaryIconPath = rebaseAssetPath(project.primaryIconPath, from: previousContainer, to: folder)
                project.darkIconPath = rebaseAssetPath(project.darkIconPath, from: previousContainer, to: folder)
                project.tintedIconPath = rebaseAssetPath(project.tintedIconPath, from: previousContainer, to: folder)
                let source = folder.appendingPathComponent("Source", isDirectory: true)
                if fileManager.fileExists(atPath: source.path) {
                    project.sourceRootPath = source.path
                }
                recovered.append(project)
                continue
            }

            // Best-effort migration for older project folders that predate
            // per-project manifests. Never remove or rewrite their source files.
            let source = folder.appendingPathComponent("Source", isDirectory: true)
            guard fileManager.fileExists(atPath: source.path) else { continue }

            let checkout = IDEGitHubClient.checkout(in: source)
            let sourceType: SavedProjectSource = checkout == nil ? .files : .github
            let attributes = try? fileManager.attributesOfItem(atPath: folder.path)
            let created = attributes?[.creationDate] as? Date ?? Date()
            let name = inferredProjectName(at: source)
            let project = SavedMobileProject(
                id: id,
                name: name,
                description: "",
                source: sourceType,
                sourceRootPath: source.path,
                containerPath: folder.path,
                repository: checkout?.repository,
                branch: checkout?.branch,
                primaryIconPath: nil,
                darkIconPath: nil,
                tintedIconPath: nil,
                createdAt: created,
                lastOpenedAt: created
            )
            recovered.append(project)
        }
        return recovered.sorted { $0.lastOpenedAt > $1.lastOpenedAt }
    }

    private static func inferredProjectName(at source: URL) -> String {
        let manifestURL = source.appendingPathComponent("xtool-mobile.json")
        if let data = try? Data(contentsOf: manifestURL),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let name = object["name"] as? String,
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return source.lastPathComponent
    }

    private static func projectMetadataURL(for project: SavedMobileProject) -> URL {
        project.containerURL.appendingPathComponent("Project.json")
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

    /// Measures every XTool-managed sandbox directory, including project
    /// Documents and Library data such as the downloaded SDK/runtime.
    static func storageBytes() throws -> Int64 {
        var total: Int64 = 0
        for directory in try appDataDirectories() {
            guard FileManager.default.fileExists(atPath: directory.path) else { continue }
            total += try folderSize(directory)
        }
        return total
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
        let fileManager = FileManager.default
        for project in projects {
            try MobileModuleCache.clear(in: project.buildsURL)
            let binaryCache = project.sourceRoot.appendingPathComponent(".xtool-mobile-cache", isDirectory: true)
            if fileManager.fileExists(atPath: binaryCache.path) {
                try fileManager.removeItem(at: binaryCache)
            }
        }

        let caches = try fileManager.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let temporary = fileManager.temporaryDirectory
        // Keep system-provided directory roots intact. Frameworks may retain
        // these URLs and expect the directories to remain available.
        try removeContents(of: caches)
        try removeContents(of: temporary)
    }

    static func deleteAllLocalData() throws {
        for directory in try appDataDirectories() {
            try removeContents(of: directory)
        }
    }

    private static func removeContents(of directory: URL) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directory.path) else { return }
        let contents = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: []
        )
        for item in contents {
            try fileManager.removeItem(at: item)
        }
    }

    private static func appDataDirectories() throws -> [URL] {
        let fileManager = FileManager.default
        let documents = try fileManager.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let library = try fileManager.url(for: .libraryDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return [documents, library, fileManager.temporaryDirectory]
    }

    private static func folderSize(_ root: URL) throws -> Int64 {
        let fileManager = FileManager.default
        var enumerationError: Error?
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey],
            options: [],
            errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else {
            throw MobileProjectBuildError.invalid("XTool could not inspect the app data folder: \(root.lastPathComponent).")
        }

        var total: Int64 = 0
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        if let enumerationError { throw enumerationError }
        return total
    }

    private static func rebaseAssetPath(_ path: String?, from oldContainer: URL, to newContainer: URL) -> String? {
        guard let path else { return nil }
        let oldRoot = oldContainer.standardizedFileURL.path
        let candidate = URL(fileURLWithPath: path).standardizedFileURL.path
        guard candidate == oldRoot || candidate.hasPrefix(oldRoot + "/") else { return path }
        let relative = String(candidate.dropFirst(oldRoot.count))
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return relative.isEmpty ? newContainer.path : newContainer.appendingPathComponent(relative).path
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
        try projectsDirectory().appendingPathComponent("XToolProjectLibrary.json")
    }

    private static func legacyIndexFileURL() throws -> URL {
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
