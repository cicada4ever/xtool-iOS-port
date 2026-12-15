import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

struct ProjectCreationView: View {
    let onCreate: (ProjectCreationDraft) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var description = ""
    @State private var source = SavedProjectSource.github
    @State private var iconData: Data?
    @State private var iconPreview: UIImage?
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var showingIconImporter = false
    @State private var errorMessage = ""
    @State private var isLoadingIcon = false

    private var canCreate: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isLoadingIcon
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Application") {
                    HStack(spacing: 13) {
                        Group {
                            if let iconPreview {
                                Image(uiImage: iconPreview)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                                    .overlay {
                                        Image(systemName: "app")
                                            .font(.title)
                                            .foregroundStyle(.secondary)
                                    }
                            }
                        }
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                        VStack(alignment: .leading, spacing: 7) {
                            Text("Project icon")
                                .font(.subheadline.weight(.medium))
                            HStack(spacing: 10) {
                                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                                    Label("Photos", systemImage: "photo")
                                        .frame(minHeight: 44)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.regular)

                                Button {
                                    showingIconImporter = true
                                } label: {
                                    Label("Files", systemImage: "folder")
                                        .frame(minHeight: 44)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.regular)
                            }
                        }
                        Spacer(minLength: 0)
                    }

                    TextField("Application name", text: $name)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()

                    TextField("Description (optional)", text: $description, axis: .vertical)
                        .lineLimit(2...4)
                }

                Section("Source") {
                    Picker("Import source", selection: $source) {
                        Text("GitHub").tag(SavedProjectSource.github)
                        Text("Files").tag(SavedProjectSource.files)
                    }
                    .pickerStyle(.segmented)

                    Label(
                        source == .github
                            ? "Choose a repository after creating the project."
                            : "Choose a project folder after creating the project.",
                        systemImage: source == .github ? "chevron.left.forwardslash.chevron.right" : "folder"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }

                if isLoadingIcon {
                    Section {
                        ProgressView("Preparing project icon…")
                    }
                }

                if !errorMessage.isEmpty {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("New Project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        onCreate(
                            ProjectCreationDraft(
                                name: name,
                                description: description,
                                source: source,
                                iconData: iconData
                            )
                        )
                        dismiss()
                    }
                    .disabled(!canCreate)
                }
            }
            .fileImporter(
                isPresented: $showingIconImporter,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                do {
                    guard let url = try result.get().first else { return }
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let values = try url.resourceValues(forKeys: [.fileSizeKey])
                    guard (values.fileSize ?? 0) <= 25 * 1024 * 1024 else {
                        throw AppIconSelectionError.imageTooLarge
                    }
                    try setIcon(Data(contentsOf: url, options: .mappedIfSafe))
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            .onChange(of: selectedPhoto) { item in
                guard let item else { return }
                Task {
                    isLoadingIcon = true
                    defer {
                        isLoadingIcon = false
                        selectedPhoto = nil
                    }
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self) else {
                            throw AppIconSelectionError.unsupportedImage
                        }
                        try setIcon(data)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
        }
    }

    private func setIcon(_ data: Data) throws {
        guard let image = UIImage(data: data), image.cgImage != nil else {
            throw AppIconSelectionError.unsupportedImage
        }
        iconData = image.pngData()
        iconPreview = image
        errorMessage = ""
    }
}

struct ProjectLibraryHomeView: View {
    let projects: [SavedMobileProject]
    let errorMessage: String
    let onRetry: () -> Void
    let onCreate: () -> Void
    let onOpen: (SavedMobileProject) -> Void
    let onDelete: (SavedMobileProject) -> Void

    @AppStorage("xtool.project.layout") private var layout = "grid"
    @State private var projectToDelete: SavedMobileProject?
    @State private var showingDeleteConfirmation = false

    private var gridColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 150), spacing: 12)]
    }

    var body: some View {
        Group {
            if projects.isEmpty, !errorMessage.isEmpty {
                libraryErrorState
            } else if projects.isEmpty {
                emptyState
            } else if layout == "grid" {
                ScrollView {
                    LazyVGrid(columns: gridColumns, spacing: 12) {
                        ForEach(projects) { project in
                            projectCard(project)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
            } else {
                List {
                    ForEach(projects) { project in
                        projectRow(project)
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .confirmationDialog(
            "Delete this project?",
            isPresented: $showingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete project and all builds", role: .destructive) {
                if let projectToDelete {
                    onDelete(projectToDelete)
                }
                projectToDelete = nil
            }
            Button("Cancel", role: .cancel) {
                projectToDelete = nil
            }
        } message: {
            Text("This removes the project's source folder, saved builds, logs, notes and artifacts from this device.")
        }
    }

    private var libraryErrorState: some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            Text("Projects couldn’t be loaded")
                .font(.title3.weight(.semibold))
            Text(errorMessage)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .frame(maxWidth: 340)
            Button(action: onRetry) {
                Label("Try Again", systemImage: "arrow.clockwise")
                    .frame(minWidth: 140, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(28)
    }

    private var emptyState: some View {
        VStack(spacing: 15) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 43, weight: .light))
                .foregroundStyle(.secondary)
            VStack(spacing: 5) {
                Text("No projects yet")
                    .font(.title3.weight(.semibold))
                Text("Create a project to keep its source, app icon, builds, logs and artifacts together.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
            }
            Button(action: onCreate) {
                Label("Create your first project", systemImage: "plus")
                    .frame(minWidth: 210, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(28)
    }

    private func projectCard(_ project: SavedMobileProject) -> some View {
        Button {
            onOpen(project)
        } label: {
            VStack(alignment: .leading, spacing: 11) {
                projectIcon(project, size: 62)
                VStack(alignment: .leading, spacing: 4) {
                    Text(project.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(project.description.isEmpty ? sourceLabel(project) : project.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(minHeight: 30, alignment: .topLeading)
                }
                HStack(spacing: 5) {
                    Image(systemName: "hammer")
                        .font(.caption2)
                    Text("\(MobileProjectLibraryStore.buildFolders(for: project).count) builds")
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 144, alignment: .leading)
            .padding(14)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) {
                projectToDelete = project
                showingDeleteConfirmation = true
            } label: {
                Label("Delete project", systemImage: "trash")
            }
        }
    }

    private func projectRow(_ project: SavedMobileProject) -> some View {
        Button {
            onOpen(project)
        } label: {
            HStack(spacing: 13) {
                projectIcon(project, size: 54)
                VStack(alignment: .leading, spacing: 4) {
                    Text(project.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(project.description.isEmpty ? sourceLabel(project) : project.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("\(MobileProjectLibraryStore.buildFolders(for: project).count) builds")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                projectToDelete = project
                showingDeleteConfirmation = true
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .contextMenu {
            Button(role: .destructive) {
                projectToDelete = project
                showingDeleteConfirmation = true
            } label: {
                Label("Delete project", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func projectIcon(_ project: SavedMobileProject, size: CGFloat) -> some View {
        if let path = project.primaryIconPath,
           let image = UIImage(contentsOfFile: path) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)
                .fill(Color.accentColor.opacity(0.12))
                .frame(width: size, height: size)
                .overlay {
                    Image(systemName: "app")
                        .font(.system(size: size * 0.39, weight: .regular))
                        .foregroundStyle(Color.accentColor)
                }
        }
    }

    private func sourceLabel(_ project: SavedMobileProject) -> String {
        project.source == .github ? (project.repository ?? "GitHub project") : "Files project"
    }
}
