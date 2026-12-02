import Foundation
import SwiftUI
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

    static func save(_ value: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "XToolIDE",
            kSecAttrAccount as String: account,
        ]
        if value.isEmpty {
            SecItemDelete(query as CFDictionary)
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
    @Published var userCode = ""
    @Published var verificationURL: URL?
    @Published var account = ""

    private var restored = false
    private var token = IDESecretStore.read("github")
    private var operation: Task<Void, Never>?

    struct Baseline: Codable, Hashable {
        let sha: String
        let hash: String
    }

    struct Checkout: Codable, Hashable {
        let repository: String
        let branch: String
        let commit: String
        let files: [String: Baseline]
    }

    struct Repository: Identifiable, Hashable {
        let fullName: String
        let description: String
        let isPrivate: Bool
        let defaultBranch: String
        var id: String { fullName }
    }

    struct LocalChange: Identifiable, Hashable {
        let path: String
        let kind: String
        var id: String { path }
    }

    /// Reads a stable snapshot of project files for a GitHub push.
    /// Kept synchronous because DirectoryEnumerator cannot be iterated directly
    /// from an async context with the current SDK.
    static func filesForPush(in root: URL) throws -> [String: Data] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) else {
            throw MobileProjectBuildError.invalid("Could not scan the local project.")
        }

        var localFiles: [String: Data] = [:]
        var totalBytes = 0
        for case let fileURL as URL in enumerator {
            let relative = String(fileURL.path.dropFirst(root.path.count + 1))
            if relative == ".xtool" || relative.hasPrefix(".xtool/") {
                if relative == ".xtool" { enumerator.skipDescendants() }
                continue
            }
            let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let data = try Data(contentsOf: fileURL)
            guard data.count <= 20_000_000 else {
                throw MobileProjectBuildError.invalid("File exceeds the 20 MB push limit: \(relative)")
            }
            totalBytes += data.count
            guard totalBytes <= 200_000_000, localFiles.count < 2000 else {
                throw MobileProjectBuildError.invalid("Push supports up to 2,000 regular files / 200 MB.")
            }
            _ = try MobileWorkspaceTools.destination(relative, in: root)
            localFiles[relative] = data
        }
        return localFiles
    }

    static func localChanges(in root: URL) -> [LocalChange] {
        guard let checkout = checkout(in: root) else { return [] }
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) else { return [] }

        var found: [String: String] = [:]
        for case let fileURL as URL in enumerator {
            let path = String(fileURL.path.dropFirst(root.path.count + 1))
            if path == ".xtool" || path.hasPrefix(".xtool/") {
                if path == ".xtool" { enumerator.skipDescendants() }
                continue
            }
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let data = try? Data(contentsOf: fileURL) else { continue }
            let hash = Self.hash(data)
            if let baseline = checkout.files[path] {
                if baseline.hash != hash { found[path] = "Modified" }
            } else {
                found[path] = "Added"
            }
        }

        for path in checkout.files.keys where found[path] == nil {
            let file = root.appendingPathComponent(path)
            if !fm.fileExists(atPath: file.path) {
                found[path] = "Deleted"
            }
        }
        return found.map { LocalChange(path: $0.key, kind: $0.value) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    @Published var repositories: [Repository] = []
    @Published var branches: [String] = []
    @Published var selectedBranch = ""

    static func checkout(in root: URL) -> Checkout? {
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

    private func oauthURL(_ path: String) throws -> URL {
        guard let url = URL(string: "https://github.com/" + path) else {
            throw MobileProjectBuildError.invalid("GitHub sign-in returned an invalid request path.")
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
            throw MobileProjectBuildError.invalid("Unexpected GitHub list response")
        }
        return values
    }

    private func apiWrite(_ path: String, method: String, body: [String: Any]) async throws -> [String: Any] {
        var request = URLRequest(url: try apiURL(path))
        request.httpMethod = method
        request.timeoutInterval = 60
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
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
            throw MobileProjectBuildError.invalid("Unexpected GitHub write response")
        }
        return object
    }

    func loadRepositories(query: String = "") async {
        guard !busy else { return }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        status = "Loading repositories…"
        do {
            let values: [[String: Any]]
            if query.isEmpty {
                guard !account.isEmpty else {
                    repositories = []
                    status = "Sign in to browse your repositories, or search public repositories by name."
                    return
                }
                values = try await apiArray("user/repos?per_page=100&sort=updated&direction=desc")
            } else {
                let searchCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
                let encoded = query.addingPercentEncoding(withAllowedCharacters: searchCharacters) ?? query
                let result = try await api("search/repositories?q=\(encoded)&per_page=50&sort=updated")
                values = result["items"] as? [[String: Any]] ?? []
            }
            repositories = values.compactMap { item in
                guard let fullName = item["full_name"] as? String else { return nil }
                return Repository(
                    fullName: fullName,
                    description: item["description"] as? String ?? "",
                    isPrivate: item["private"] as? Bool ?? false,
                    defaultBranch: item["default_branch"] as? String ?? "main"
                )
            }
            status = "Found \(repositories.count) repositories."
        } catch {
            lastError = String(describing: error)
            status = "Could not load repositories"
        }
    }

    func selectRepository(_ fullName: String, defaultBranch: String? = nil) async {
        let parts = fullName.split(separator: "/")
        guard parts.count == 2 else { return }
        status = "Loading branches…"
        do {
            let values = try await apiArray(
                "repos/\(component(String(parts[0])))/\(component(String(parts[1])))/branches?per_page=100"
            )
            branches = values.compactMap { $0["name"] as? String }.sorted()
            selectedBranch = defaultBranch.flatMap { branches.contains($0) ? $0 : nil } ?? branches.first ?? "main"
            status = "Choose a branch, then import the repository."
        } catch {
            branches = []
            lastError = String(describing: error)
            status = "Could not load branches"
        }
    }

    private func oauth(_ path: String, fields: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: try oauthURL(path))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(
            fields.sorted(by: { $0.key < $1.key })
                .map { component($0.key) + "=" + component($0.value) }
                .joined(separator: "&").utf8
        )
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MobileProjectBuildError.invalid("GitHub sign-in request failed")
        }
        return object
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
                credentialWarning = "Connected for this session, but Keychain could not save the token. Re-enter it after restarting XTool."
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

    func login(clientID input: String) {
        let clientID = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy else { return }
        guard !clientID.isEmpty else {
            status = "Enter an OAuth app client ID with Device Flow enabled, or use a personal access token."
            return
        }
        busy = true
        lastError = ""
        operation = Task {
            defer {
                busy = false
                userCode = ""
                verificationURL = nil
            }
            do {
                let start = try await oauth("login/device/code", fields: ["client_id": clientID, "scope": "repo"])
                guard let device = start["device_code"] as? String,
                      let code = start["user_code"] as? String,
                      let uri = start["verification_uri"] as? String,
                      let url = URL(string: uri),
                      url.scheme == "https", url.host == "github.com" else {
                    throw MobileProjectBuildError.invalid(
                        "GitHub could not start device sign-in (\(start["error"] as? String ?? "invalid response")). Check your OAuth client ID and enable Device Flow, or use a personal access token."
                    )
                }
                userCode = code
                verificationURL = url
                status = "Enter the code on GitHub, then return here."
                var interval = max(5, start["interval"] as? Int ?? 5)
                let expires = Date().addingTimeInterval(Double(start["expires_in"] as? Int ?? 900))
                while Date() < expires {
                    try await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
                    let result = try await oauth(
                        "login/oauth/access_token",
                        fields: [
                            "client_id": clientID,
                            "device_code": device,
                            "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                        ]
                    )
                    if let accessToken = result["access_token"] as? String {
                        try await useToken(accessToken)
                        return
                    }
                    switch result["error"] as? String {
                    case "authorization_pending":
                        continue
                    case "slow_down":
                        interval += 5
                    default:
                        throw MobileProjectBuildError.invalid(
                            "GitHub sign-in ended: \(result["error"] as? String ?? "unknown response")"
                        )
                    }
                }
                status = "Sign-in code expired. Start again."
            } catch is CancellationError {
                status = "Cancelled"
            } catch {
                lastError = String(describing: error)
                status = "GitHub action failed"
            }
        }
    }

    func cancel() {
        operation?.cancel()
    }

    func usePublicAccess() {
        guard !busy else { return }
        token = ""
        account = ""
        lastError = ""
        status = "Public access for this session. Saved token remains in Keychain."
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
            status = "Signed out"
        } catch {
            lastError = String(describing: error)
            status = "GitHub action failed"
        }
    }

    /// Snapshot-based GitHub sync. Pulls keep local-only files and reject
    /// conflicts when a remotely changed path has also changed locally.
    func synchronize(repository input: String, branch requestedBranch: String, root: URL) async throws {
        var repository = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if repository.hasPrefix("https://github.com/") {
            repository = String(repository.dropFirst("https://github.com/".count))
        }
        while repository.hasSuffix("/") { repository.removeLast() }
        if repository.hasSuffix(".git") { repository.removeLast(4) }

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
        let repo = try await api(prefix)
        let requestedBranch = requestedBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        let branch = requestedBranch.isEmpty ? (repo["default_branch"] as? String ?? "main") : requestedBranch
        let commitObject = try await api(prefix + "/commits/" + component(branch))
        guard let commitSHA = commitObject["sha"] as? String,
              let details = commitObject["commit"] as? [String: Any],
              let tree = details["tree"] as? [String: Any],
              let treeSHA = tree["sha"] as? String else {
            throw MobileProjectBuildError.invalid("Could not resolve branch")
        }

        let response = try await api(prefix + "/git/trees/" + component(treeSHA) + "?recursive=1")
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
            // Snapshot sync intentionally leaves very large tracked blobs alone. This keeps
            // repository backups/artifacts local without forcing GitHub's base64 blob API
            // through the XTool app process. Existing local copies are preserved.
            .filter { !oversizedPaths.contains($0) }
            .filter { remote[$0]?.sha != baseline[$0]?.sha }
            .sorted()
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
        for (index, path) in changed.enumerated() {
            try Task.checkCancellation()
            status = "Downloading \(index + 1)/\(changed.count): \(path)"
            guard let entry = remote[path] else {
                next.removeValue(forKey: path)
                continue
            }
            let blob = try await api(prefix + "/git/blobs/" + component(entry.sha))
            guard blob["encoding"] as? String == "base64",
                  let content = blob["content"] as? String,
                  let data = Data(base64Encoded: content, options: .ignoreUnknownCharacters),
                  data.count <= 20_000_000 else {
                throw MobileProjectBuildError.invalid("Unsupported or oversized blob: \(path)")
            }
            let staged = try MobileWorkspaceTools.destination(path, in: stage)
            try fm.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: staged)
            next[path] = Baseline(sha: entry.sha, hash: Self.hash(data))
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
                if let entry = remote[path] {
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data(contentsOf: stage.appendingPathComponent(path)).write(to: target, options: .atomic)
                    try fm.setAttributes(
                        [.posixPermissions: entry.mode == "100755" ? 0o755 : 0o644],
                        ofItemAtPath: target.path
                    )
                } else {
                    try fm.removeItem(at: target)
                }
            }
            let metadata = Checkout(repository: repository, branch: branch, commit: commitSHA, files: next)
            let metadataURL = root.appendingPathComponent(".xtool/github.json")
            try fm.createDirectory(at: metadataURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(metadata).write(to: metadataURL, options: .atomic)
        } catch {
            for path in applied.reversed() {
                let target = root.appendingPathComponent(path)
                let saved = backup.appendingPathComponent(path)
                if fm.fileExists(atPath: saved.path) {
                    try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? Data(contentsOf: saved).write(to: target, options: .atomic)
                } else {
                    try? fm.removeItem(at: target)
                }
            }
            throw error
        }

        if oversizedPaths.isEmpty {
            status = "Updated \(changed.count) files at \(commitSHA.prefix(8)). Local-only changes preserved."
        } else {
            status = "Updated \(changed.count) files at \(commitSHA.prefix(8)). Skipped \(oversizedPaths.count) tracked blob(s) over 20 MB; existing local copies preserved."
        }
    }

    func diffPreview(path: String, root: URL) async throws -> String {
        guard let checkout = Self.checkout(in: root) else {
            throw MobileProjectBuildError.invalid("This project has no GitHub checkout metadata.")
        }
        let parts = checkout.repository.split(separator: "/")
        guard parts.count == 2 else {
            throw MobileProjectBuildError.invalid("Invalid repository metadata.")
        }
        let prefix = "repos/\(component(String(parts[0])))/\(component(String(parts[1])))"
        let commit = try await api(prefix + "/git/commits/" + checkout.commit)
        guard let tree = commit["tree"] as? [String: Any],
              let treeSHA = tree["sha"] as? String else {
            throw MobileProjectBuildError.invalid("Could not load the base commit tree.")
        }
        let treeResponse = try await api(prefix + "/git/trees/" + component(treeSHA) + "?recursive=1")
        guard let entries = treeResponse["tree"] as? [[String: Any]] else {
            throw MobileProjectBuildError.invalid("Could not load the base file tree.")
        }

        var original = Data()
        if let entry = entries.first(where: { $0["path"] as? String == path }),
           let blobSHA = entry["sha"] as? String {
            let blob = try await api(prefix + "/git/blobs/" + component(blobSHA))
            guard let encoded = blob["content"] as? String,
                  let decoded = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters) else {
                throw MobileProjectBuildError.invalid("Could not decode the original file.")
            }
            original = decoded
        }
        let localURL = try MobileWorkspaceTools.destination(path, in: root)
        let current = FileManager.default.fileExists(atPath: localURL.path)
            ? try Data(contentsOf: localURL)
            : Data()

        guard let oldText = String(data: original, encoding: .utf8),
              let newText = String(data: current, encoding: .utf8) else {
            return "Binary file comparison is not available.\n\nPath: \(path)\nOriginal: \(original.count) bytes\nLocal: \(current.count) bytes"
        }
        let oldLines = oldText.components(separatedBy: "\n")
        let newLines = newText.components(separatedBy: "\n")
        let difference = newLines.difference(from: oldLines)
        var output = ["--- a/\(path)", "+++ b/\(path)", ""]
        for change in difference {
            switch change {
            case .remove(_, let line, _):
                output.append("-" + line)
            case .insert(_, let line, _):
                output.append("+" + line)
            }
        }
        if output.count == 3 {
            output.append("No textual differences.")
        }
        return output.joined(separator: "\n")
    }

    /// Pushes a reviewed working-tree snapshot through GitHub's Git database API.
    /// It refuses to overwrite a branch that moved since the last successful pull.
    func pushLocalChanges(root: URL, message: String) async throws {
        guard !token.isEmpty else {
            throw MobileProjectBuildError.invalid("Connect a GitHub account with repository Contents write access before pushing.")
        }
        guard let checkout = Self.checkout(in: root) else {
            throw MobileProjectBuildError.invalid("Import this repository into XTool before pushing.")
        }
        let commitMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !commitMessage.isEmpty else {
            throw MobileProjectBuildError.invalid("Enter a commit message.")
        }

        let parts = checkout.repository.split(separator: "/")
        guard parts.count == 2 else {
            throw MobileProjectBuildError.invalid("Invalid repository metadata.")
        }
        let prefix = "repos/\(component(String(parts[0])))/\(component(String(parts[1])))"
        let refPath = prefix + "/git/ref/heads/" + component(checkout.branch)
        let ref = try await api(refPath)
        guard let refObject = ref["object"] as? [String: Any],
              let remoteHead = refObject["sha"] as? String,
              remoteHead == checkout.commit else {
            throw MobileProjectBuildError.invalid("The GitHub branch has new commits. Pull and resolve changes before pushing.")
        }

        let commit = try await api(prefix + "/git/commits/" + checkout.commit)
        guard let tree = commit["tree"] as? [String: Any],
              let baseTree = tree["sha"] as? String else {
            throw MobileProjectBuildError.invalid("Could not read the current GitHub tree.")
        }

        let localFiles = try Self.filesForPush(in: root)

        let changed = Set(localFiles.keys).union(checkout.files.keys)
            .filter { localFiles[$0].map(Self.hash) != checkout.files[$0]?.hash }
            .sorted()
        guard !changed.isEmpty else {
            status = "No local changes to push."
            return
        }

        var treeEntries: [[String: Any]] = []
        var nextFiles = checkout.files
        for (index, path) in changed.enumerated() {
            try Task.checkCancellation()
            status = "Preparing commit \(index + 1)/\(changed.count): \(path)"
            guard let data = localFiles[path] else {
                treeEntries.append(["path": path, "mode": "100644", "type": "blob", "sha": NSNull()])
                nextFiles.removeValue(forKey: path)
                continue
            }
            let blob = try await apiWrite(
                prefix + "/git/blobs",
                method: "POST",
                body: ["content": data.base64EncodedString(), "encoding": "base64"]
            )
            guard let blobSHA = blob["sha"] as? String else {
                throw MobileProjectBuildError.invalid("GitHub did not return a blob identifier for \(path).")
            }
            treeEntries.append(["path": path, "mode": "100644", "type": "blob", "sha": blobSHA])
            nextFiles[path] = Baseline(sha: blobSHA, hash: Self.hash(data))
        }

        let newTree = try await apiWrite(
            prefix + "/git/trees",
            method: "POST",
            body: ["base_tree": baseTree, "tree": treeEntries]
        )
        guard let treeSHA = newTree["sha"] as? String else {
            throw MobileProjectBuildError.invalid("GitHub did not create the commit tree.")
        }
        let newCommit = try await apiWrite(
            prefix + "/git/commits",
            method: "POST",
            body: ["message": commitMessage, "tree": treeSHA, "parents": [checkout.commit]]
        )
        guard let commitSHA = newCommit["sha"] as? String else {
            throw MobileProjectBuildError.invalid("GitHub did not create the commit.")
        }
        _ = try await apiWrite(
            refPath,
            method: "PATCH",
            body: ["sha": commitSHA, "force": false]
        )

        let metadata = Checkout(
            repository: checkout.repository,
            branch: checkout.branch,
            commit: commitSHA,
            files: nextFiles
        )
        let metadataURL = root.appendingPathComponent(".xtool/github.json")
        try FileManager.default.createDirectory(at: metadataURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(metadata).write(to: metadataURL, options: .atomic)
        status = "Pushed \(changed.count) changed file(s) in commit \(commitSHA.prefix(8))."
    }

    func performPush(root: URL, message: String) {
        guard !busy else { return }
        busy = true
        lastError = ""
        operation = Task {
            defer { busy = false }
            do {
                try await pushLocalChanges(root: root, message: message)
            } catch is CancellationError {
                status = "Push cancelled."
            } catch {
                lastError = String(describing: error)
                status = "GitHub push failed"
            }
        }
    }

    func perform(repository: String, branch: String, root: URL, completion: @escaping (URL) -> Void) {
        guard !busy else { return }
        busy = true
        lastError = ""
        operation = Task {
            defer { busy = false }
            do {
                try await synchronize(repository: repository, branch: branch, root: root)
                completion(root)
            } catch is CancellationError {
                status = "Cancelled; existing project files were preserved."
            } catch {
                lastError = String(describing: error)
                status = "GitHub action failed"
            }
        }
    }
}

struct IDEGitHubView: View {
    let projectRoot: URL?
    let prepareMutation: () throws -> Void
    let onOpen: (URL) -> Void
    @ObservedObject var client: IDEGitHubClient

    @AppStorage("githubOAuthClientID") private var clientID = ""
    @State private var tab = "Repositories"
    @State private var repository = ""
    @State private var branch = ""
    @State private var personalToken = ""
    @State private var repositorySearch = ""
    @State private var commitMessage = "Update from XTool"
    @State private var workingChanges: [IDEGitHubClient.LocalChange] = []
    @State private var showingDiff = false
    @State private var diffTitle = "Diff"
    @State private var diffText = ""
    @State private var error = ""

    private func refreshWorkingChanges() {
        guard let root = projectRoot else {
            workingChanges = []
            return
        }
        workingChanges = IDEGitHubClient.localChanges(in: root)
    }

    var body: some View {
        VStack(spacing: 0) {
            IDEConnectionBanner(
                title: tab == "Projects" ? "Projects" : "GitHub",
                subtitle: bannerSubtitle,
                symbol: tab == "Projects" ? "square.grid.2x2" : "point.3.connected.trianglepath.dotted",
                connected: tab == "Projects" || !client.account.isEmpty
            )

            Picker("Workspace", selection: $tab) {
                Text("Repositories").tag("Repositories")
                Text("Projects").tag("Projects")
                Text("Account").tag("Account")
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.bottom, 12)

            Form {
                switch tab {
                case "Projects":
                    IDEProjectManagerView(currentRoot: projectRoot, onOpen: onOpen)
                case "Account":
                    accountSection
                default:
                    repositorySection
                }

                if tab != "Projects" {
                    Section("Activity") {
                        if client.busy {
                            ProgressView(client.status)
                            Button("Cancel") { client.cancel() }
                        } else {
                            Text(client.status)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        if !client.credentialWarning.isEmpty {
                            Text(client.credentialWarning)
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        if !client.lastError.isEmpty {
                            Label(client.lastError, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                                .textSelection(.enabled)
                        }
                        if !error.isEmpty {
                            Text(error)
                                .foregroundStyle(.orange)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(tab == "Projects" ? "Project Manager" : "GitHub")
        .task {
            await client.restoreAccount()
            await client.loadRepositories()
            refreshWorkingChanges()
        }
        .onChange(of: client.busy) { isBusy in
            if !isBusy { refreshWorkingChanges() }
        }
        .sheet(isPresented: $showingDiff) {
            NavigationStack {
                ScrollView {
                    Text(diffText)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .navigationTitle(diffTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showingDiff = false }
                    }
                }
            }
        }
    }

    private var bannerSubtitle: String {
        if tab == "Projects" {
            return projectRoot.map { "Current: \($0.lastPathComponent)" } ?? "Manage projects saved on this device"
        }
        return client.account.isEmpty
            ? "Import public projects without signing in"
            : "Signed in as @" + client.account
    }

    @ViewBuilder
    private var repositorySection: some View {
        Section {
            Label("Import a project from GitHub", systemImage: "arrow.down.doc")
                .font(.headline)
            TextField("Repository URL or owner/repository", text: $repository)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            TextField("Branch · leave blank for default", text: $branch)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button {
                importRepository()
            } label: {
                Label("Import repository", systemImage: "arrow.down.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(client.busy || repository.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button {
                tab = "Projects"
            } label: {
                Label("Open Project Manager", systemImage: "square.grid.2x2")
            }

            if client.account.isEmpty {
                Button("Connect an account for private repositories") { tab = "Account" }
            }
        } footer: {
            Text("Source files are downloaded to Projects. Buildable projects need xtool-mobile.json; dependencies may need host preparation.")
        }

        Section("Browse repositories") {
            TextField("Search repositories", text: $repositorySearch)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { Task { await client.loadRepositories(query: repositorySearch) } }
            Button {
                Task { await client.loadRepositories(query: repositorySearch) }
            } label: {
                Label("Search / Refresh", systemImage: "magnifyingglass")
            }
            .disabled(client.busy)

            if client.repositories.isEmpty {
                Text(client.account.isEmpty
                     ? "Sign in to see your repositories. You can search public repositories by name."
                     : "No repositories loaded yet. Tap Search / Refresh.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(client.repositories) { item in
                    Button {
                        repository = item.fullName
                        branch = item.defaultBranch
                        Task { await client.selectRepository(item.fullName, defaultBranch: item.defaultBranch) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: item.isPrivate ? "lock.fill" : "globe")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.fullName)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.primary)
                                if !item.description.isEmpty {
                                    Text(item.description)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                Text(item.isPrivate ? "Private" : "Public")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if !client.branches.isEmpty {
                Picker("Branch", selection: $client.selectedBranch) {
                    ForEach(client.branches, id: \.self) { value in
                        Text(value).tag(value)
                    }
                }
                .onChange(of: client.selectedBranch) { value in
                    branch = value
                }
                Button {
                    branch = client.selectedBranch
                    importRepository()
                } label: {
                    Label("Import selected repository", systemImage: "arrow.down.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(client.busy || repository.isEmpty || client.selectedBranch.isEmpty)
            }
        }

        if let root = projectRoot, let checkout = IDEGitHubClient.checkout(in: root) {
            Section("Current checkout") {
                Label(checkout.repository, systemImage: "folder")
                    .font(.headline)
                Text("\(checkout.branch) · \(checkout.commit.prefix(8))")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Button("Pull latest changes") {
                    do {
                        error = ""
                        try prepareMutation()
                        client.perform(
                            repository: checkout.repository,
                            branch: checkout.branch,
                            root: root,
                            completion: onOpen
                        )
                    } catch {
                        self.error = String(describing: error)
                    }
                }
                .disabled(client.busy)

                TextField("Commit message", text: $commitMessage)
                Button {
                    do {
                        error = ""
                        try prepareMutation()
                        client.performPush(root: root, message: commitMessage)
                    } catch {
                        self.error = String(describing: error)
                    }
                } label: {
                    Label("Commit & Push changes", systemImage: "arrow.up.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(client.busy || client.account.isEmpty || commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Text("Push creates a GitHub commit from local file changes. If the remote branch moved, pull first; local files are never force-pushed.")
                    .font(.caption)
                Text("Conflicting local edits stop the pull so you can resolve them.")
                    .font(.caption)
            }

            Section("Working tree · \(workingChanges.count)") {
                Button {
                    refreshWorkingChanges()
                } label: {
                    Label("Refresh change list", systemImage: "arrow.clockwise")
                }
                if workingChanges.isEmpty {
                    Text("No local changes detected.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(workingChanges) { change in
                        Button {
                            diffTitle = change.path
                            diffText = "Loading diff…"
                            showingDiff = true
                            Task {
                                do {
                                    diffText = try await client.diffPreview(path: change.path, root: root)
                                } catch {
                                    diffText = String(describing: error)
                                }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Text(change.kind == "Added" ? "A" : (change.kind == "Deleted" ? "D" : "M"))
                                    .font(.caption.monospaced().weight(.bold))
                                    .foregroundStyle(change.kind == "Deleted" ? Color.red : Color.accentColor)
                                    .frame(width: 22)
                                Text(change.path)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var accountSection: some View {
        if !client.account.isEmpty {
            Section("Connected account") {
                Label("@" + client.account, systemImage: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                Button("Sign out", role: .destructive) { client.logout() }
                    .disabled(client.busy)
            }
        }

        Section {
            Label("Connect with a personal access token", systemImage: "key.fill")
                .font(.headline)
            Text("1. Create a fine-grained token on GitHub. Select your repositories and set Contents to Read and write so XTool can pull and push commits.")
            if let tokenURL = URL(string: "https://github.com/settings/personal-access-tokens/new") {
                Link("Create token on GitHub", destination: tokenURL)
            }
            Text("2. Copy the token, return here and paste it below. Use a token, not your GitHub password.")
            SecureField("Paste GitHub token", text: $personalToken)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Connect GitHub") {
                Task {
                    await client.connectToken(personalToken)
                    if client.lastError.isEmpty {
                        personalToken = ""
                        tab = "Repositories"
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(client.busy || personalToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } footer: {
            Text("Saved on this device in Keychain. Private organization repositories may require organization approval.")
        }

        Section("Other options") {
            Button("Continue with public repositories") {
                client.usePublicAccess()
                tab = "Repositories"
            }
            .disabled(client.busy)

            DisclosureGroup("Advanced: OAuth device sign-in") {
                Text("Requires your own registered GitHub OAuth app with Device Flow enabled. A GitHub username is not a client ID.")
                    .font(.caption)
                if let registrationURL = URL(string: "https://github.com/settings/developers") {
                    Link("Register an OAuth app", destination: registrationURL)
                }
                TextField("OAuth client ID", text: $clientID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Get sign-in code") { client.login(clientID: clientID) }
                    .disabled(client.busy || clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !client.userCode.isEmpty {
                Text(client.userCode)
                    .font(.title.monospaced())
                    .textSelection(.enabled)
                if let url = client.verificationURL {
                    Link("Open GitHub to enter this code", destination: url)
                }
                Text("Return here after approving. You can close this panel while sign-in finishes.")
                    .font(.caption)
            }
        }
    }

    private func importRepository() {
        do {
            error = ""
            try prepareMutation()
            guard let documentsDirectory = FileManager.default.urls(
                for: .documentDirectory,
                in: .userDomainMask
            ).first else {
                error = "The app's Documents folder is unavailable."
                return
            }
            let root = documentsDirectory
                .appendingPathComponent("Projects/GitHub-\(UUID().uuidString.prefix(8))", isDirectory: true)
            client.perform(repository: repository, branch: branch, root: root) { url in
                onOpen(url)
            }
        } catch {
            self.error = String(describing: error)
        }
    }
}
