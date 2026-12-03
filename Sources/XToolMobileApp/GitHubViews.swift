import SwiftUI
import UIKit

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
                HStack(spacing: 12) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.title2)
                        .foregroundStyle(.tint)
                        .frame(width: 42, height: 42)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Import a project")
                            .font(.headline)
                        Text("Your selected branch is saved locally and can be refreshed before each build.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(14)
                .modifier(GitHubGlassCardModifier())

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
        .navigationTitle("Choose Repository")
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
                .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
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
                    .modifier(GitHubGlassCardModifier())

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
    @Environment(\\.dismiss) private var dismiss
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
