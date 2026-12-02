import SwiftUI
import UniformTypeIdentifiers
import PhotosUI
import Photos
import UIKit
import XToolMobileCore

private struct CompactGlassButtonModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

struct AppIconSectionView: View {
    @Binding var appIconAssets: MobileAppIconAssets?
    let isBuildingProject: Bool

    @State private var appIconPreview: UIImage?
    @State private var selectedPhotoIcon: PhotosPickerItem?
    @State private var showingIconImporter = false
    @State private var isPreparingIcon = false
    @State private var iconSelectionError: String?

    var body: some View {
        Section("App Icon") {
            HStack(spacing: 16) {
                Group {
                    if let appIconPreview {
                        Image(uiImage: appIconPreview)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                            Image(systemName: "app.dashed")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 68, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityLabel(
                    appIconAssets == nil ? "Project default app icon" : "Selected custom app icon"
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text(appIconAssets == nil ? "Project icon" : "Custom icon selected")
                        .font(.subheadline.weight(.medium))
                    Text("Choose a photo or a file.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                if appIconAssets != nil {
                    Button("Reset", role: .destructive, action: resetCustomAppIcon)
                        .font(.footnote)
                        .disabled(isBuildingProject || isPreparingIcon)
                }
            }

            iconPickerControls
                .disabled(isBuildingProject || isPreparingIcon)

            if isPreparingIcon {
                ProgressView("Preparing icon…")
                    .controlSize(.small)
            }

            if let iconSelectionError {
                Label(iconSelectionError, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .fileImporter(
            isPresented: $showingIconImporter,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            importAppIcon(result)
        }
        .onAppear {
            restoreCustomAppIcon()
        }
        .onChange(of: selectedPhotoIcon) { item in
            guard let item else { return }
            Task {
                await importPhotoIcon(item)
            }
        }
    }

    private var iconPickerControls: some View {
        HStack(spacing: 10) {
            PhotosPicker(
                selection: $selectedPhotoIcon,
                matching: .images,
                photoLibrary: .shared()
            ) {
                Label("Photos", systemImage: "photo")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .contentShape(Rectangle())
            }
            .modifier(CompactGlassButtonModifier())
            .controlSize(.small)
            .frame(maxWidth: .infinity)

            Button {
                showingIconImporter = true
            } label: {
                Label("Files", systemImage: "folder")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .contentShape(Rectangle())
            }
            .modifier(CompactGlassButtonModifier())
            .controlSize(.small)
            .frame(maxWidth: .infinity)
        }
    }

    private func restoreCustomAppIcon() {
        guard let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            return
        }

        let directory = applicationSupport.appendingPathComponent(
            "XToolMobileCustomAppIcon",
            isDirectory: true
        )
        guard let restored = AppIconSelection.restore(from: directory) else { return }
        appIconPreview = restored.preview
        appIconAssets = restored.assets
    }

    private func importPhotoIcon(_ item: PhotosPickerItem) async {
        isPreparingIcon = true
        defer {
            isPreparingIcon = false
            selectedPhotoIcon = nil
        }

        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                throw AppIconSelectionError.unsupportedImage
            }
            try saveCustomAppIcon(data)
        } catch {
            iconSelectionError = error.localizedDescription
        }
    }

    private func importAppIcon(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }

            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            if let fileSize = values.fileSize, fileSize > 25 * 1024 * 1024 {
                throw AppIconSelectionError.imageTooLarge
            }
            try saveCustomAppIcon(Data(contentsOf: url, options: .mappedIfSafe))
        } catch {
            iconSelectionError = error.localizedDescription
        }
    }

    private func saveCustomAppIcon(_ data: Data) throws {
        guard !isBuildingProject else { return }
        guard let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            throw AppIconSelectionError.renderingFailed
        }

        let directory = applicationSupport.appendingPathComponent(
            "XToolMobileCustomAppIcon",
            isDirectory: true
        )
        let prepared = try AppIconSelection.prepare(data: data, in: directory)
        appIconPreview = prepared.preview
        appIconAssets = prepared.assets
        iconSelectionError = nil
    }

    private func resetCustomAppIcon() {
        guard !isBuildingProject else { return }
        if let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first {
            let directory = applicationSupport.appendingPathComponent(
                "XToolMobileCustomAppIcon",
                isDirectory: true
            )
            try? FileManager.default.removeItem(at: directory)
        }
        appIconAssets = nil
        appIconPreview = nil
        selectedPhotoIcon = nil
        iconSelectionError = nil
    }
}
