import SwiftUI
import UIKit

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

private struct GitHubCardSurfaceModifier: ViewModifier {
    var cornerRadius: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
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
        Form {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Import a project")
                            .font(.body.weight(.semibold))
                        Text("Choose a repository and branch. The source is saved locally and can be refreshed before each build.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } icon: {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.title2)
                        .foregroundStyle(.tint)
                }
                .padding(.vertical, 4)
            }

            Section {
                TextField("owner/repository or GitHub URL", text: $repository)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.done)

                if !usesListedRepository {
                    TextField("Branch (optional)", text: $branch)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                } else if !client.branches.isEmpty {
                    Picker("Branch", selection: $client.selectedBranch) {
                        ForEach(client.branches, id: \.self) { value in
                            Text(value).tag(value)
                        }
                    }
                    .pickerStyle(.menu)
                    .onChange(of: client.selectedBranch) { value in
                        branch = value
                    }
                }
            } header: {
                Text("Repository")
            } footer: {
                Text("Public repositories work without connecting an account.")
            }

            if client.account.isEmpty {
                Section {
                    Button {
                        showingAccountSheet = true
                    } label: {
                        Label("Connect GitHub account", systemImage: "person.crop.circle.badge.plus")
                    }
                } footer: {
                    Text("Connect to browse private repositories and your GitHub repository list.")
                }
            } else {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Your repositories")
                                .font(.body.weight(.semibold))
                            Text("@\(client.account)")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            Task { await client.loadRepositories() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .disabled(client.loadingRepositories || client.busy)
                        .accessibilityLabel("Refresh repositories")
                    }

                }

                if client.loadingRepositories && client.repositories.isEmpty {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Loading repositories")
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if filteredRepositories.isEmpty {
                    Section {
                        Label("No repositories found", systemImage: "tray")
                            .foregroundStyle(.secondary)
                        Text(repositorySearch.isEmpty
                             ? "No repositories are available for this account."
                             : "Try a different search.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        ForEach(filteredRepositories) { item in
                            repositoryRow(item)
                        }
                    }
                }

                if client.loadingBranches {
                    Section {
                        HStack(spacing: 9) {
                            ProgressView()
                            Text("Loading branches")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if !client.lastError.isEmpty {
                Section {
                    Label(client.lastError, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                } header: {
                    Text("GitHub")
                }
            }

            if !client.credentialWarning.isEmpty {
                Section {
                    Label(client.credentialWarning, systemImage: "lock.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                } header: {
                    Text("Account")
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .searchable(
            text: $repositorySearch,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search repositories"
        )
        .navigationTitle("Choose Repository")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button {
                    showingAccountSheet = true
                } label: {
                    Image(systemName: client.account.isEmpty ? "person.crop.circle" : "person.crop.circle.badge.checkmark")
                }
                .accessibilityLabel(client.account.isEmpty ? "Connect GitHub account" : "GitHub account settings")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            importActionBar
        }
        .sheet(isPresented: $showingAccountSheet) {
            GitHubAccountSheet(
                client: client,
                isPresented: $showingAccountSheet,
                personalToken: $personalToken
            )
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

    private func repositoryRow(_ item: IDEGitHubClient.Repository) -> some View {
        let isSelected = client.selectedRepository == item.fullName

        return Button {
            repository = item.fullName
            branch = item.defaultBranch
            client.selectRepositoryImmediately(
                item.fullName,
                defaultBranch: item.defaultBranch
            )
            Task {
                await client.loadBranches(
                    for: item.fullName,
                    defaultBranch: item.defaultBranch
                )
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: item.isPrivate ? "lock.fill" : "chevron.left.forwardslash.chevron.right")
                    .foregroundStyle(.secondary)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.fullName)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !item.description.isEmpty {
                        Text(item.description)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
                            Text(client.status)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                }

                Button("Cancel import", role: .cancel) {
                    client.cancel()
                }
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            Button(action: importRepository) {
                Label(client.busy ? "Importing…" : "Import project",
                      systemImage: client.busy ? "arrow.triangle.2.circlepath" : "arrow.down.circle")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(client.busy || !canImport)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(.bar)
        .animation(.easeInOut(duration: 0.22), value: client.busy)
        .animation(.easeInOut(duration: 0.18), value: client.downloadCompleted)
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

private struct GitHubAccountSheet: View {
    @ObservedObject var client: IDEGitHubClient
    @Binding var isPresented: Bool
    @Binding var personalToken: String

    var body: some View {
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
                    .modifier(GitHubCardSurfaceModifier())

                    Button(role: .destructive) {
                        client.logout()
                        isPresented = false
                    } label: {
                        Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Connect your GitHub account")
                            .font(.headline)
                        Text(
                            "Use a fine-grained personal access token with repository Contents " +
                            "read access. Your token is stored in the iOS Keychain."
                        )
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
                                    isPresented = false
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
                    .modifier(GitHubCardSurfaceModifier())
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
                        isPresented = false
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}


struct IDEGitHubAccountView: View {
    @ObservedObject var client: IDEGitHubClient
    @Environment(\.dismiss) private var dismiss
    @State private var showingAccount = true
    @State private var personalToken = ""

    var body: some View {
        GitHubAccountSheet(
            client: client,
            isPresented: $showingAccount,
            personalToken: $personalToken
        )
        .onChange(of: showingAccount) { isPresented in
            if !isPresented {
                dismiss()
            }
        }
        .task {
            await client.restoreAccount()
        }
    }
}
