import Foundation
import CryptoKit
import Security
import XToolMobileCore

enum IDESecretStore {
    static func read(_ account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "XToolIDE",
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var value: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func clearAll() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "XToolIDE",
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw MobileProjectBuildError.invalid(
                "Could not remove XTool credentials from Keychain (\(status))"
            )
        }
    }

    static func save(_ value: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "XToolIDE",
            kSecAttrAccount as String: account,
        ]
        if value.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw MobileProjectBuildError.invalid(
                    "Could not remove credential from Keychain (\(status))"
                )
            }
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let result = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if result == errSecItemNotFound {
            let added = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
            guard added == errSecSuccess else {
                throw MobileProjectBuildError.invalid("Could not store credential in Keychain (\(added))")
            }
        } else if result != errSecSuccess {
            throw MobileProjectBuildError.invalid("Could not update Keychain (\(result))")
        }
    }
}

@MainActor
final class IDEGitHubClient: ObservableObject {
    @Published var status = "Public repositories are ready to import."
    @Published var lastError = ""
    @Published var credentialWarning = ""
    @Published var busy = false
    @Published var account = ""

    private var restored = false
    private var token = IDESecretStore.read("github")
    private var operation: Task<Void, Never>?

    @Published var repositories: [Repository] = []
    @Published var branches: [String] = []
    @Published var selectedRepository = ""
    @Published var selectedBranch = ""
    @Published var loadingRepositories = false
    @Published var loadingBranches = false
    @Published private(set) var downloadTotal = 0
    @Published private(set) var downloadCompleted = 0
    @Published private(set) var importedProjectURL: URL?

    struct Baseline: Codable, Hashable, Sendable {
        let sha: String
        let hash: String
    }

    struct Checkout: Codable, Hashable, Sendable {
        let repository: String
        let branch: String
        let commit: String
        let files: [String: Baseline]
        let commitMessage: String?
        let commitDate: String?
    }

    struct Repository: Identifiable, Hashable {
        let fullName: String
        let description: String
        let isPrivate: Bool
        let defaultBranch: String

        var id: String { fullName }
    }

    nonisolated static func checkout(in root: URL) -> Checkout? {
        (try? Data(contentsOf: root.appendingPathComponent(".xtool/github.json")))
            .flatMap { try? JSONDecoder().decode(Checkout.self, from: $0) }
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func component(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
    }

    private func apiURL(_ path: String) throws -> URL {
        guard let url = URL(string: "https://api.github.com/" + path) else {
            throw MobileProjectBuildError.invalid("GitHub API returned an invalid request path.")
        }
        return url
    }

    private func api(_ path: String) async throws -> [String: Any] {
        var request = URLRequest(url: try apiURL(path))
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        if !token.isEmpty {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let http = response as? HTTPURLResponse
            throw MobileProjectBuildError.invalid(
                MobileConnectionSettings.githubFailure(
                    status: http?.statusCode ?? 0,
                    rateLimited: http?.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
                )
            )
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MobileProjectBuildError.invalid("Unexpected GitHub response")
        }
        return object
    }

    private func apiArray(_ path: String) async throws -> [[String: Any]] {
        var request = URLRequest(url: try apiURL(path))
        request.timeoutInterval = 45
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        if !token.isEmpty {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let http = response as? HTTPURLResponse
            throw MobileProjectBuildError.invalid(
                MobileConnectionSettings.githubFailure(
                    status: http?.statusCode ?? 0,
                    rateLimited: http?.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
                )
            )
        }
        guard let values = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw MobileProjectBuildError.invalid("Unexpected GitHub repository list response")
        }
        return values
    }

    func useToken(_ value: String) async throws {
        let previous = token
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            throw MobileProjectBuildError.invalid("Paste a personal access token from GitHub. Your password will not work here.")
        }
        token = value
        do {
            let user = try await api("user")
            try Task.checkCancellation()
            do {
                try IDESecretStore.save(token, account: "github")
                credentialWarning = ""
            } catch {
                credentialWarning =
                    "Connected for this session, but Keychain could not save the token. " +
                    "Re-enter it after restarting XTool."
            }
            account = user["login"] as? String ?? "GitHub"
            status = "Connected as \(account)"
        } catch {
            token = previous
            throw error
        }
    }

    func restoreAccount() async {
        guard !restored, !busy else { return }
        restored = true
        guard !token.isEmpty else { return }
        await connectToken(token)
    }

    func loadRepositories() async {
        guard !account.isEmpty else {
            repositories = []
            status = "Connect your GitHub account to browse its repositories."
            return
        }
        loadingRepositories = true
        lastError = ""
        status = "Loading your repositories…"
        defer { loadingRepositories = false }

        do {
            // Request every repository relationship and both visibility levels.
            // Fetch every page so accounts with more than 100 repos are complete.
            var values: [[String: Any]] = []
            let pageSize = 100
            for page in 1...100 {
                let pageValues = try await apiArray(
                    "user/repos?visibility=all&affiliation=owner,collaborator,organization_member" +
                    "&per_page=\(pageSize)&page=\(page)&sort=updated&direction=desc"
                )
                values.append(contentsOf: pageValues)
                if pageValues.count < pageSize {
                    break
                }
            }

            var seen = Set<String>()
            repositories = values.compactMap { item in
                guard let fullName = item["full_name"] as? String,
                      seen.insert(fullName.lowercased()).inserted else { return nil }
                return Repository(
                    fullName: fullName,
                    description: item["description"] as? String ?? "",
                    isPrivate: item["private"] as? Bool ?? false,
                    defaultBranch: item["default_branch"] as? String ?? "main"
                )
            }
            if !selectedRepository.isEmpty,
               !repositories.contains(where: { $0.fullName == selectedRepository }) {
                selectedRepository = ""
                selectedBranch = ""
                branches = []
            }
            let privateCount = repositories.filter(\.isPrivate).count
            status = "Loaded \(repositories.count) repositories (\(privateCount) private)."
        } catch {
            lastError = String(describing: error)
            status = "Could not load your repositories."
        }
    }

    func selectRepositoryImmediately(_ fullName: String, defaultBranch: String) {
        selectedRepository = fullName
        selectedBranch = defaultBranch
        branches = []
        loadingBranches = true
        lastError = ""
        status = "Selected \(fullName). Loading branches…"
    }

    func loadBranches(for fullName: String, defaultBranch: String) async {
        guard selectedRepository.caseInsensitiveCompare(fullName) == .orderedSame else { return }
        let parts = fullName.split(separator: "/")
        guard parts.count == 2 else {
            if selectedRepository.caseInsensitiveCompare(fullName) == .orderedSame {
                loadingBranches = false
                lastError = "Invalid repository name."
            }
            return
        }

        defer {
            if selectedRepository.caseInsensitiveCompare(fullName) == .orderedSame {
                loadingBranches = false
            }
        }

        do {
            let values = try await apiArray(
                "repos/\(component(String(parts[0])))/\(component(String(parts[1])))/branches?per_page=100"
            )
            guard selectedRepository.caseInsensitiveCompare(fullName) == .orderedSame else { return }
            branches = values.compactMap { $0["name"] as? String }.sorted()
            if !branches.contains(selectedBranch) {
                selectedBranch = branches.first ?? defaultBranch
            }
            status = "Selected \(fullName). Choose a branch to import."
        } catch {
            guard selectedRepository.caseInsensitiveCompare(fullName) == .orderedSame else { return }
            lastError = String(describing: error)
            status = "Could not load repository branches."
        }
    }

    func selectRepository(_ fullName: String, defaultBranch: String) async {
        selectRepositoryImmediately(fullName, defaultBranch: defaultBranch)
        await loadBranches(for: fullName, defaultBranch: defaultBranch)
    }

    func connectToken(_ value: String) async {
        guard !busy else { return }
        busy = true
        lastError = ""
        status = "Checking GitHub account…"
        defer { busy = false }
        do {
            try await useToken(value)
        } catch {
            lastError = String(describing: error)
            status = "Account connection failed"
        }
    }

    func cancel() {
        operation?.cancel()
    }

    func logout() {
        guard !busy else { return }
        cancel()
        lastError = ""
        restored = true
        do {
            try IDESecretStore.save("", account: "github")
            token = ""
            account = ""
            repositories = []
            branches = []
            selectedRepository = ""
            selectedBranch = ""
            status = "Signed out"
        } catch {
            lastError = String(describing: error)
            status = "GitHub action failed"
        }
    }

    func synchronize(repository input: String, branch requestedBranch: String, root: URL) async throws {
        var repository = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var branchFromURL = ""
        let candidateURL = repository.contains("://") ? repository : "https://" + repository
        if let components = URLComponents(string: candidateURL),
           let host = components.host?.lowercased(),
           host == "github.com" || host == "www.github.com" {
            let pathParts = components.path.split(separator: "/").map(String.init)
            if pathParts.count >= 2 {
                var repositoryName = pathParts[1]
                if repositoryName.hasSuffix(".git") {
                    repositoryName.removeLast(4)
                }
                repository = pathParts[0] + "/" + repositoryName
                if pathParts.count >= 4, pathParts[2] == "tree" {
                    branchFromURL = pathParts.dropFirst(3).joined(separator: "/")
                }
            }
        } else {
            while repository.hasSuffix("/") { repository.removeLast() }
            if repository.hasSuffix(".git") { repository.removeLast(4) }
        }

        let parts = repository.split(separator: "/")
        guard parts.count == 2,
              parts.allSatisfy({ part in
                  part.allSatisfy { ch in
                      ch.isASCII && (ch.isLetter || ch.isNumber || "-_.".contains(ch))
                  }
              }) else {
            throw MobileProjectBuildError.invalid("Use owner/repository or its GitHub URL")
        }

        let prefix = "repos/\(component(String(parts[0])))/\(component(String(parts[1])))"
        MobileBackgroundExecution.shared.updateProgress(
            completed: 0,
            total: 4,
            subtitle: "Connecting to GitHub"
        )
        let repo = try await api(prefix)
        MobileBackgroundExecution.shared.updateProgress(
            completed: 1,
            total: 4,
            subtitle: "Resolving repository branch"
        )
        let requestedBranch = requestedBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        let branch = !requestedBranch.isEmpty
            ? requestedBranch
            : (!branchFromURL.isEmpty ? branchFromURL : (repo["default_branch"] as? String ?? "main"))
        let commitObject = try await api(prefix + "/commits/" + component(branch))
        MobileBackgroundExecution.shared.updateProgress(
            completed: 2,
            total: 4,
            subtitle: "Reading repository tree"
        )
        guard let commitSHA = commitObject["sha"] as? String,
              let details = commitObject["commit"] as? [String: Any],
              let tree = details["tree"] as? [String: Any],
              let treeSHA = tree["sha"] as? String else {
            throw MobileProjectBuildError.invalid("Could not resolve branch")
        }

        let response = try await api(prefix + "/git/trees/" + component(treeSHA) + "?recursive=1")
        MobileBackgroundExecution.shared.updateProgress(
            completed: 3,
            total: 4,
            subtitle: "Preparing repository files"
        )
        guard response["truncated"] as? Bool != true,
              let treeEntries = response["tree"] as? [[String: Any]] else {
            throw MobileProjectBuildError.invalid("Repository tree is too large for snapshot import")
        }
        let entries = treeEntries.filter { $0["type"] as? String != "tree" }
        let oversizedPaths = Set(
            entries.compactMap { entry -> String? in
                guard (entry["size"] as? Int ?? 0) > 20_000_000 else { return nil }
                return entry["path"] as? String
            }
        )
        let totalBytes = entries.reduce(0) { $0 + ($1["size"] as? Int ?? 0) }
        guard entries.count <= 2000,
              totalBytes <= 200_000_000,
              entries.allSatisfy({ ["100644", "100755"].contains($0["mode"] as? String ?? "") }) else {
            throw MobileProjectBuildError.invalid(
                "Snapshot import supports up to 2,000 regular files / 200 MB. Submodules and symlinks require a prepared project."
            )
        }

        let previous = Self.checkout(in: root)
        if let previous,
           previous.repository != repository || previous.branch != branch {
            throw MobileProjectBuildError.invalid("Import another branch into a new folder")
        }
        let baseline = previous?.files ?? [:]

        var remote: [String: (sha: String, mode: String)] = [:]
        for entry in entries {
            guard let path = entry["path"] as? String,
                  let blob = entry["sha"] as? String,
                  let mode = entry["mode"] as? String else {
                throw MobileProjectBuildError.invalid("Malformed repository entry")
            }
            _ = try MobileWorkspaceTools.destination(path, in: root)
            guard !remote.keys.contains(where: { $0.lowercased() == path.lowercased() }) else {
                throw MobileProjectBuildError.invalid("Repository has colliding paths: \(path)")
            }
            remote[path] = (blob, mode)
        }

        let changed = Set(remote.keys)
            .union(baseline.keys)
            .filter { !oversizedPaths.contains($0) }
            .filter { remote[$0]?.sha != baseline[$0]?.sha }
            .sorted()
        downloadTotal = changed.count
        downloadCompleted = 0
        status = changed.isEmpty ? "Project is already up to date." : "Downloading sources…"
        let progressFileCount = max(changed.count, 1)
        MobileBackgroundExecution.shared.updateProgress(
            completed: progressFileCount * 3,
            total: progressFileCount * 4,
            subtitle: changed.isEmpty ? "Repository is already up to date" : "Downloading \(changed.count) changed files"
        )
        let fm = FileManager.default

        func currentHash(_ path: String) throws -> String? {
            let url = try MobileWorkspaceTools.destination(path, in: root)
            return fm.fileExists(atPath: url.path) ? Self.hash(try Data(contentsOf: url)) : nil
        }

        for path in changed {
            guard try currentHash(path) == baseline[path]?.hash else {
                throw MobileProjectBuildError.invalid(
                    "Pull conflict: \(path). Local changes were preserved. Resolve it or import a fresh snapshot."
                )
            }
        }

        let stage = root.appendingPathComponent(".xtool/Incoming/\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }

        var next = baseline
        // Keep a small bounded number of GitHub blob requests in flight. This
        // avoids one network round-trip per file while respecting API limits.
        let maximumConcurrentDownloads = 6
        for batchStart in stride(from: 0, to: changed.count, by: maximumConcurrentDownloads) {
            try Task.checkCancellation()
            let batchEnd = min(batchStart + maximumConcurrentDownloads, changed.count)
            let batch = Array(changed[batchStart..<batchEnd])
            let results = try await withThrowingTaskGroup(
                of: (String, Data?).self,
                returning: [(String, Data?)].self
            ) { group in
                for path in batch {
                    guard let entry = remote[path] else {
                        group.addTask { (path, nil) }
                        continue
                    }
                    group.addTask {
                        let blob = try await self.api(prefix + "/git/blobs/" + self.component(entry.sha))
                        guard blob["encoding"] as? String == "base64",
                              let content = blob["content"] as? String,
                              let data = Data(base64Encoded: content, options: .ignoreUnknownCharacters),
                              data.count <= 20_000_000 else {
                            throw MobileProjectBuildError.invalid("Unsupported or oversized blob: \(path)")
                        }
                        return (path, data as Data?)
                    }
                }

                var downloaded: [(String, Data?)] = []
                for try await result in group {
                    downloaded.append(result)
                }
                return downloaded
            }

            for (path, data) in results {
                try Task.checkCancellation()
                guard let data else {
                    next.removeValue(forKey: path)
                    downloadCompleted += 1
                    MobileBackgroundExecution.shared.updateProgress(
                        completed: progressFileCount * 3 + downloadCompleted,
                        total: progressFileCount * 4,
                        subtitle: "Importing \(downloadCompleted) of \(max(downloadTotal, 1)) files"
                    )
                    continue
                }
                guard let entry = remote[path] else {
                    throw MobileProjectBuildError.invalid("Repository entry disappeared during import: \(path)")
                }
                let staged = try MobileWorkspaceTools.destination(path, in: stage)
                try fm.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: staged)
                next[path] = Baseline(sha: entry.sha, hash: Self.hash(data))
                downloadCompleted += 1
                MobileBackgroundExecution.shared.updateProgress(
                    completed: progressFileCount * 3 + downloadCompleted,
                    total: progressFileCount * 4,
                    subtitle: "Importing \(downloadCompleted) of \(max(downloadTotal, 1)) files"
                )
            }
        }

        for path in changed {
            guard try currentHash(path) == baseline[path]?.hash else {
                throw MobileProjectBuildError.invalid("File changed while downloading: \(path)")
            }
        }

        let backup = root.appendingPathComponent(".xtool/PullBackups/\(UUID().uuidString)", isDirectory: true)
        var applied: [String] = []
        do {
            for path in changed {
                let target = try MobileWorkspaceTools.destination(path, in: root)
                if fm.fileExists(atPath: target.path) {
                    let saved = backup.appendingPathComponent(path)
                    try fm.createDirectory(at: saved.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.copyItem(at: target, to: saved)
                }
                applied.append(path)
                if remote[path] != nil {
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data(contentsOf: stage.appendingPathComponent(path)).write(to: target, options: .atomic)
                    try fm.setAttributes(
                        [.posixPermissions: remote[path]?.mode == "100755" ? 0o755 : 0o644],
                        ofItemAtPath: target.path
                    )
                } else {
                    try fm.removeItem(at: target)
                }
            }
            let commitMessage = details["message"] as? String
            let committer = details["committer"] as? [String: Any]
            let commitDate = committer?["date"] as? String
            let metadata = Checkout(
                repository: repository,
                branch: branch,
                commit: commitSHA,
                files: next,
                commitMessage: commitMessage,
                commitDate: commitDate
            )
            let metadataURL = root.appendingPathComponent(".xtool/github.json")
            try fm.createDirectory(at: metadataURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(metadata).write(to: metadataURL, options: .atomic)
        } catch {
            for path in applied.reversed() {
                let target = try MobileWorkspaceTools.destination(path, in: root)
                if let saved = try? MobileWorkspaceTools.destination(path, in: backup),
                   fm.fileExists(atPath: saved.path) {
                    try? fm.removeItem(at: target)
                    try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? fm.copyItem(at: saved, to: target)
                } else {
                    try? fm.removeItem(at: target)
                }
            }
            throw error
        }
        status = "Imported \(repository) · \(branch) · \(commitSHA.prefix(8))"
        MobileBackgroundExecution.shared.updateProgress(
            completed: progressFileCount * 4,
            total: progressFileCount * 4,
            subtitle: "Repository import complete"
        )
    }

    func refreshSavedProject(repository: String, branch: String, root: URL) async throws {
        guard !busy else {
            throw MobileProjectBuildError.invalid("Another GitHub request is already running.")
        }
        busy = true
        lastError = ""
        downloadTotal = 0
        downloadCompleted = 0
        status = "Checking GitHub updates…"
        defer { busy = false }

        do {
            try await synchronize(repository: repository, branch: branch, root: root)
            status = "Project source refreshed."
        } catch {
            lastError = String(describing: error)
            status = "Project refresh failed."
            throw error
        }
    }

    func perform(
        repository: String,
        branch: String,
        root: URL,
        completion: @escaping @MainActor (URL) -> Void
    ) {
        guard !busy else { return }
        busy = true
        lastError = ""
        downloadTotal = 0
        downloadCompleted = 0
        importedProjectURL = nil
        status = "Preparing GitHub import…"
        operation = Task { @MainActor in
            defer { busy = false }
            do {
                try await MobileBackgroundExecution.shared.perform(
                    title: "Importing GitHub repository",
                    subtitle: repository,
                    onExpiration: {
                        self.operation?.cancel()
                    }
                ) {
                    try await self.synchronize(repository: repository, branch: branch, root: root)
                }
                importedProjectURL = root
                completion(root)
            } catch is CancellationError {
                status = "Cancelled; existing project files were preserved."
            } catch {
                lastError = String(describing: error)
                status = "GitHub import failed"
            }
        }
    }

    
    func clearSavedCredentials() throws {
        operation?.cancel()
        operation = nil
        try IDESecretStore.clearAll()
        token = ""
        restored = false
        account = ""
        repositories = []
        branches = []
        selectedRepository = ""
        selectedBranch = ""
        lastError = ""
        credentialWarning = ""
        status = "Public repositories are ready to import."
    }
}
