import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit
import XToolMobileCore

struct AppIconSectionView: View {
    @Binding var appIconAssets: MobileAppIconAssets?
    @Binding var darkAppIconAssets: MobileAppIconAssets?
    @Binding var tintedAppIconAssets: MobileAppIconAssets?
    let isBuildingProject: Bool
    let projectContainer: URL?
    let onPrimaryIconChanged: (String?) -> Void
    let onDarkIconChanged: (String?) -> Void
    let onTintedIconChanged: (String?) -> Void

    var body: some View {
        Section("App Icons") {
            AppIconSlotView(
                title: "Default",
                subtitle: "Used as the main app icon",
                prefix: "",
                directory: slotDirectory("Primary"),
                assets: $appIconAssets,
                isBuildingProject: isBuildingProject,
                onChanged: onPrimaryIconChanged
            )
            AppIconSlotView(
                title: "Dark",
                subtitle: "Optional alternate for dark appearance",
                prefix: "Dark",
                directory: slotDirectory("Dark"),
                assets: $darkAppIconAssets,
                isBuildingProject: isBuildingProject,
                onChanged: onDarkIconChanged
            )
            AppIconSlotView(
                title: "Tinted",
                subtitle: "Optional tinted alternate",
                prefix: "Tinted",
                directory: slotDirectory("Tinted"),
                assets: $tintedAppIconAssets,
                isBuildingProject: isBuildingProject,
                onChanged: onTintedIconChanged
            )

            Text("Files supports SVG logos as well as PNG, JPEG, and HEIC images.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text(
                "Dark and tinted files are embedded as alternate icon choices. " +
                "Automatic Home Screen appearance switching requires a compiled iOS asset catalog."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func slotDirectory(_ name: String) -> URL {
        let base = projectContainer ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("XToolIconSlots", isDirectory: true)
        return base.appendingPathComponent("Icon Variants", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }
}

private struct AppIconSlotView: View {
    let title: String
    let subtitle: String
    let prefix: String
    let directory: URL
    @Binding var assets: MobileAppIconAssets?
    let isBuildingProject: Bool
    let onChanged: (String?) -> Void

    @State private var preview: UIImage?
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var showingFileImporter = false
    @State private var isPreparing = false
    @State private var errorMessage = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Group {
                    if let preview {
                        Image(uiImage: preview)
                            .resizable()
                            .scaledToFill()
                    } else {
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                            .overlay {
                                Image(systemName: "app")
                                    .font(.title2)
                                    .foregroundStyle(.tertiary)
                            }
                    }
                }
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Text(assets == nil ? subtitle : "Custom icon selected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                if assets != nil {
                    Button("Reset", role: .destructive, action: reset)
                        .font(.caption)
                        .frame(minHeight: 44)
                        .disabled(isBuildingProject || isPreparing)
                }
            }

            HStack(spacing: 9) {
                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Label("Photos", systemImage: "photo")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                Button {
                    showingFileImporter = true
                } label: {
                    Label("Files", systemImage: "folder")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
            .disabled(isBuildingProject || isPreparing)

            if isPreparing {
                ProgressView("Preparing icon…")
                    .controlSize(.small)
            }
            if !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 5)
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.image, UTType(filenameExtension: "svg") ?? .data],
            allowsMultipleSelection: false
        ) { result in
            importFile(result)
        }
        .task(id: directory.path) {
            preview = nil
            assets = nil
            restore()
        }
        .onChange(of: selectedPhoto) { item in
            guard let item else { return }
            Task {
                isPreparing = true
                defer {
                    isPreparing = false
                    selectedPhoto = nil
                }
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else {
                        throw AppIconSelectionError.unsupportedImage
                    }
                    try await prepare(data)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func restore() {
        guard let result = AppIconSelection.restore(from: directory, prefix: prefix) else { return }
        preview = result.preview
        assets = result.assets
        onChanged(directory.appendingPathComponent("Source.png").path)
    }

    private func importFile(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            guard (values.fileSize ?? 0) <= 25 * 1024 * 1024 else {
                throw AppIconSelectionError.imageTooLarge
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            Task {
                isPreparing = true
                defer { isPreparing = false }
                do {
                    try await prepare(data)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func prepare(_ data: Data) async throws {
        guard !isBuildingProject else { return }
        let prepared = try await AppIconSelection.prepare(data: data, in: directory, prefix: prefix)
        preview = prepared.preview
        assets = prepared.assets
        errorMessage = ""
        onChanged(directory.appendingPathComponent("Source.png").path)
    }

    private func reset() {
        guard !isBuildingProject else { return }
        try? FileManager.default.removeItem(at: directory)
        assets = nil
        preview = nil
        selectedPhoto = nil
        errorMessage = ""
        onChanged(nil)
    }
}
