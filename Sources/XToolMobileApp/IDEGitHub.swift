import Foundation
import SwiftUI
import UIKit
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

    @Published var repositories: [Repository] = []
    @Published var branches: [String] = []
    @Published var selectedRepository = ""
    @Published var selectedBranch = ""
    @Published var loadingRepositories = false
    @Published var loadingBranches = false
    @Published private(set) var downloadTotal = 0
    @Published private(set) var downloadCompleted = 0
    @Published private(set) var importedProjectURL: URL?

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
                    "user/repos?visibility=all&affiliation=owner,collaborator,organization_member&per_page=\(pageSize)&page=\(page)&sort=updated&direction=desc"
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

    func selectRepository(_ fullName: String, defaultBranch: String) async {
        selectedRepository = fullName
        selectedBranch = defaultBranch
        branches = []
        loadingBranches = true
        lastError = ""
        status = "Loading branches for \(fullName)…"
        defer { loadingBranches = false }

        let parts = fullName.split(separator: "/")
        guard parts.count == 2 else {
            lastError = "Invalid repository name."
            return
        }

        do {
            let values = try await apiArray(
                "repos/\(component(String(parts[0])))/\(component(String(parts[1])))/branches?per_page=100"
            )
            branches = values.compactMap { $0["name"] as? String }.sorted()
            if !branches.contains(selectedBranch) {
                selectedBranch = branches.first ?? defaultBranch
            }
            status = "Selected \(fullName). Choose a branch to import."
        } catch {
            lastError = String(describing: error)
            status = "Could not load repository branches."
        }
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
        downloadTotal = changed.count
        downloadCompleted = 0
        status = changed.isEmpty ? "Project is already up to date." : "Downloading sources…"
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
            guard let entry = remote[path] else {
                next.removeValue(forKey: path)
                downloadCompleted = index + 1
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
            downloadCompleted = index + 1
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
                try await synchronize(repository: repository, branch: branch, root: root)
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
}

private struct GitHubGlassButtonModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

private struct GitHubProminentGlassButtonModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glassProminent)
        } else {
            content.buttonStyle(.borderedProminent)
        }
    }
}

private struct GitHubGlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 20

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(
                .regular,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
        } else {
            content
                .background(
                    .regularMaterial,
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color.primary.opacity(0.06), lineWidth: 1)
                }
        }
    }
}

struct IDEGitHubView: View {
    let onOpen: @MainActor (URL) -> Void
    @ObservedObject var client: IDEGitHubClient

    @State private var repository = ""
    @State private var branch = ""
    @State private var personalToken = ""
    @State private var showingAccountSheet = false
    @State private var repositorySearch = ""

    private var normalizedRepository: String {
        repository.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var usesListedRepository: Bool {
        !client.selectedRepository.isEmpty &&
        client.selectedRepository.caseInsensitiveCompare(normalizedRepository) == .orderedSame
    }

    private var importBranch: String {
        usesListedRepository ? client.selectedBranch : branch
    }

    private var canImport: Bool {
        guard !normalizedRepository.isEmpty else { return false }
        if usesListedRepository {
            return !client.loadingBranches && !client.selectedBranch.isEmpty
        }
        return true
    }

    private var filteredRepositories: [IDEGitHubClient.Repository] {
        guard !repositorySearch.isEmpty else { return client.repositories }
        return client.repositories.filter {
            $0.fullName.localizedCaseInsensitiveContains(repositorySearch) ||
            $0.description.localizedCaseInsensitiveContains(repositorySearch)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                repositoryCard

                if client.account.isEmpty {
                    connectCard
                } else {
                    repositoriesCard
                }

                if !client.lastError.isEmpty {
                    messageCard(
                        client.lastError,
                        symbol: "exclamationmark.triangle.fill",
                        tint: .orange
                    )
                }

                if !client.credentialWarning.isEmpty {
                    messageCard(
                        client.credentialWarning,
                        symbol: "lock.fill",
                        tint: .orange
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 16)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("GitHub")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingAccountSheet = true
                } label: {
                    Image(systemName: client.account.isEmpty ? "person.crop.circle" : "person.crop.circle.badge.checkmark")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .modifier(GitHubGlassButtonModifier())
                .accessibilityLabel(client.account.isEmpty ? "Connect GitHub account" : "GitHub account settings")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            importActionBar
        }
        .sheet(isPresented: $showingAccountSheet) {
            accountSheet
        }
        .animation(.easeInOut(duration: 0.22), value: client.account)
        .animation(.easeInOut(duration: 0.22), value: client.selectedRepository)
        .animation(.easeInOut(duration: 0.18), value: filteredRepositories.map(\.id))
        .task {
            await client.restoreAccount()
            if !client.account.isEmpty {
                await client.loadRepositories()
            }
        }
    }

    private var repositoryCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .foregroundStyle(.secondary)
                Text("Repository")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                if usesListedRepository, !client.branches.isEmpty {
                    Menu {
                        ForEach(client.branches, id: \.self) { value in
                            Button {
                                withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                                    client.selectedBranch = value
                                    branch = value
                                }
                            } label: {
                                if client.selectedBranch == value {
                                    Label(value, systemImage: "checkmark")
                                } else {
                                    Text(value)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(client.selectedBranch)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2.weight(.semibold))
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 10) {
                Image(systemName: "link")
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
                TextField("owner/repository or GitHub URL", text: $repository)
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .textFieldStyle(.plain)
                    .submitLabel(.done)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 13, style: .continuous))

            if !usesListedRepository {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                    TextField("Branch (optional)", text: $branch)
                        .font(.subheadline)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 40)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            Text("Public repositories work without connecting an account.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .modifier(GitHubGlassCardModifier())
    }

    private var connectCard: some View {
        Button {
            showingAccountSheet = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.circle.badge.plus")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Connect GitHub")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("Browse your repositories and private projects.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(GitHubGlassCardModifier())
    }

    private var repositoriesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Your repositories")
                        .font(.subheadline.weight(.semibold))
                    Text("@\(client.account)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    Task { await client.loadRepositories() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 32, height: 32)
                }
                .modifier(GitHubGlassButtonModifier())
                .disabled(client.loadingRepositories || client.busy)
                .accessibilityLabel("Refresh repositories")
            }

            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
                TextField("Search repositories", text: $repositorySearch)
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.plain)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if client.loadingRepositories && client.repositories.isEmpty {
                HStack(spacing: 9) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading repositories")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 66)
                .transition(.opacity)
            } else if filteredRepositories.isEmpty {
                VStack(spacing: 7) {
                    Image(systemName: "folder")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                    Text("No repositories")
                        .font(.subheadline.weight(.medium))
                    Text(repositorySearch.isEmpty ? "No repositories are available for this account." : "Try a different search.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .transition(.opacity)
            } else {
                VStack(spacing: 3) {
                    ForEach(filteredRepositories) { item in
                        repositoryRow(item)
                    }
                }
                .transition(.opacity)
            }

            if client.loadingBranches {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading branches")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .modifier(GitHubGlassCardModifier())
    }

    private func repositoryRow(_ item: IDEGitHubClient.Repository) -> some View {
        let isSelected = client.selectedRepository == item.fullName

        return Button {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                repository = item.fullName
                branch = item.defaultBranch
            }
            Task {
                await client.selectRepository(
                    item.fullName,
                    defaultBranch: item.defaultBranch
                )
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.isPrivate ? "lock.fill" : "chevron.left.forwardslash.chevron.right")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.fullName)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !item.description.isEmpty {
                        Text(item.description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.body)
                        .foregroundStyle(.tint)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.accentColor.opacity(0.10))
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func messageCard(_ message: String, symbol: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .modifier(GitHubGlassCardModifier(cornerRadius: 15))
    }

    private var importActionBar: some View {
        VStack(spacing: 8) {
            if client.busy {
                VStack(spacing: 6) {
                    if client.downloadTotal > 0 {
                        ProgressView(
                            value: Double(client.downloadCompleted),
                            total: Double(client.downloadTotal)
                        )
                        HStack {
                            Text(client.status)
                            Spacer()
                            Text("\(client.downloadCompleted)/\(client.downloadTotal)")
                                .monospacedDigit()
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(client.status)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))

                Button("Cancel import", role: .cancel) {
                    client.cancel()
                }
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .transition(.opacity)
            }

            Button(action: importRepository) {
                HStack(spacing: 8) {
                    if client.busy {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: "arrow.down.circle.fill")
                    }
                    Text(client.busy ? "Importing…" : "Import project")
                }
                .frame(maxWidth: .infinity, minHeight: 22)
            }
            .modifier(GitHubProminentGlassButtonModifier())
            .controlSize(.large)
            .disabled(client.busy || !canImport)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.regularMaterial)
        .animation(.easeInOut(duration: 0.22), value: client.busy)
        .animation(.easeInOut(duration: 0.18), value: client.downloadCompleted)
    }

    private var accountSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                if !client.account.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "person.crop.circle.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Connected")
                                .font(.headline)
                            Text("@\(client.account)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                    }
                    .padding(14)
                    .modifier(GitHubGlassCardModifier())

                    Button(role: .destructive) {
                        client.logout()
                        showingAccountSheet = false
                    } label: {
                        Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Connect your GitHub account")
                            .font(.headline)
                        Text("Use a fine-grained personal access token with repository Contents read access. Your token is stored in the iOS Keychain.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        SecureField("Personal access token", text: $personalToken)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .textFieldStyle(.roundedBorder)

                        Button {
                            Task {
                                await client.connectToken(personalToken)
                                if client.lastError.isEmpty {
                                    personalToken = ""
                                    await client.loadRepositories()
                                    showingAccountSheet = false
                                }
                            }
                        } label: {
                            HStack {
                                if client.busy {
                                    ProgressView()
                                }
                                Text(client.busy ? "Connecting…" : "Connect GitHub")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .modifier(GitHubProminentGlassButtonModifier())
                        .disabled(
                            client.busy ||
                            personalToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                    }
                    .padding(16)
                    .modifier(GitHubGlassCardModifier())
                }

                if !client.lastError.isEmpty {
                    Text(client.lastError)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }

                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("GitHub Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        showingAccountSheet = false
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func importRepository() {
        guard canImport else { return }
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
            client.perform(repository: normalizedRepository, branch: importBranch, root: root) { url in
                onOpen(url)
            }
        } catch {
            client.lastError = String(describing: error)
            client.status = "Could not create a project folder"
        }
    }
}
