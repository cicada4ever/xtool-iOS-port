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
            status = "Signed out"
        } catch {
            lastError = String(describing: error)
            status = "GitHub action failed"
        }
    }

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
            let metadata = Checkout(repository: repository, branch: branch, commit: commitSHA, files: next)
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
                status = "GitHub import failed"
            }
        }
    }
}

struct IDEGitHubView: View {
    let onOpen: (URL) -> Void
    @ObservedObject var client: IDEGitHubClient

    @State private var repository = ""
    @State private var branch = ""
    @State private var personalToken = ""
    @State private var showingAccountOptions = false

    var body: some View {
        Form {
            Section("Repository") {
                TextField("owner/repository or GitHub URL", text: $repository)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                TextField("Branch (optional)", text: $branch)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Button(action: importRepository) {
                    Label("Import project", systemImage: "arrow.down.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(client.busy || repository.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Text("Public repositories can be imported without signing in.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                DisclosureGroup("Private repositories and account access", isExpanded: $showingAccountOptions) {
                    if !client.account.isEmpty {
                        Label("Connected as @\(client.account)", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        Button("Sign out", role: .destructive) {
                            client.logout()
                        }
                        .disabled(client.busy)
                    } else {
                        SecureField("GitHub personal access token", text: $personalToken)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        Button("Connect GitHub") {
                            Task {
                                await client.connectToken(personalToken)
                                if client.lastError.isEmpty {
                                    personalToken = ""
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(client.busy || personalToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Text("Use a fine-grained token with repository Contents read access. Your token is stored in iOS Keychain.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Status") {
                if client.busy {
                    ProgressView(client.status)
                    Button("Cancel import") {
                        client.cancel()
                    }
                } else {
                    Text(client.status)
                        .foregroundStyle(.secondary)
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
            }
        }
        .navigationTitle("GitHub")
        .task {
            await client.restoreAccount()
        }
    }

    private func importRepository() {
        guard let documentsDirectory = FileManager.default.urls(
            for: .documentDirectory,
            in: .userDomainMask
        ).first else {
            client.status = "The app's Documents folder is unavailable."
            return
        }

        do {
            let projects = documentsDirectory.appendingPathComponent("Projects", isDirectory: true)
            try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
            let root = projects.appendingPathComponent(
                "GitHub-\(UUID().uuidString.prefix(8))",
                isDirectory: true
            )
            client.perform(repository: repository, branch: branch, root: root) { url in
                onOpen(url)
            }
        } catch {
            client.lastError = String(describing: error)
            client.status = "Could not create a project folder"
        }
    }
}
