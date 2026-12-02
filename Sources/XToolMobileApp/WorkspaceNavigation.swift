import Foundation
import SwiftUI
import UIKit

enum WorkspaceTab: Hashable {
    case project
    case appearance
    case preview
    case build
}

struct ManifestSetupRoute: Identifiable {
    let id = UUID()
    let root: URL
}

struct ProjectRequiredWorkspaceView: View {
    let onOpenProject: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(.secondary)

            VStack(spacing: 6) {
                Text("Import a project first")
                    .font(.title3.weight(.semibold))
                Text(
                    "This step unlocks after you import a project from GitHub " +
                    "or choose a project folder from Files."
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 320)

            Button(action: onOpenProject) {
                Label("Go to Project", systemImage: "arrow.left")
                    .frame(minWidth: 170)
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(28)
        .background(Color(uiColor: .systemGroupedBackground))
    }
}


struct WorkspaceTabContainer<
    ProjectContent: View,
    AppearanceContent: View,
    PreviewContent: View,
    BuildContent: View
>: View {
    @Binding var selection: WorkspaceTab

    let project: ProjectContent
    let appearance: AppearanceContent
    let preview: PreviewContent
    let build: BuildContent

    init(
        selection: Binding<WorkspaceTab>,
        @ViewBuilder project: () -> ProjectContent,
        @ViewBuilder appearance: () -> AppearanceContent,
        @ViewBuilder preview: () -> PreviewContent,
        @ViewBuilder build: () -> BuildContent
    ) {
        self._selection = selection
        self.project = project()
        self.appearance = appearance()
        self.preview = preview()
        self.build = build()
    }

    @ViewBuilder
    var body: some View {
        if #available(iOS 18.0, *) {
            modernTabs
        } else {
            legacyTabs
        }
    }

    @available(iOS 18.0, *)
    private var modernTabs: some View {
        TabView(selection: $selection) {
            Tab("Project", systemImage: "folder", value: .project) {
                project
            }
            Tab("Appearance", systemImage: "paintpalette", value: .appearance) {
                appearance
            }
            Tab("Preview", systemImage: "rectangle.on.rectangle", value: .preview) {
                preview
            }
            Tab("Build", systemImage: "hammer", value: .build) {
                build
            }
        }
    }

    // iOS 16–17 require tabItem; iOS 18 and later use the modern Tab API above.
    @available(iOS, deprecated: 18.0, message: "Use the modern Tab API on iOS 18 and later.")
    private var legacyTabs: some View {
        TabView(selection: $selection) {
            project
                .tabItem {
                    Label("Project", systemImage: "folder")
                }
                .tag(WorkspaceTab.project)

            appearance
                .tabItem {
                    Label("Appearance", systemImage: "paintpalette")
                }
                .tag(WorkspaceTab.appearance)

            preview
                .tabItem {
                    Label("Preview", systemImage: "rectangle.on.rectangle")
                }
                .tag(WorkspaceTab.preview)

            build
                .tabItem {
                    Label("Build", systemImage: "hammer")
                }
                .tag(WorkspaceTab.build)
        }
    }
}
