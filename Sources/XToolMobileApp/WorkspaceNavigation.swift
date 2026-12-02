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
