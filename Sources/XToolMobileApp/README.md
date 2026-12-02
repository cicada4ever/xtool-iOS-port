# XTool Mobile

XTool Mobile keeps IPA creation, project setup, and interface inspection in separate workspaces.

## Workspace flow

XTool Mobile is organized as four guided tabs:

1. **Project** — import a repository from GitHub or choose a folder from Files.
2. **Appearance** — set the app name, version, and custom icon.
3. **Preview** — inspect the preview workspace and its appearance/orientation controls.
4. **Build** — check the on-device environment, build the unsigned IPA, inspect logs, and export the result.

The Appearance, Preview, and Build tabs remain gated until a project is selected. The project screen is always available so a user can import or change a project.

When a selected project does not contain `xtool-mobile.json`, XTool tries to generate it from one detected Swift app entry point. If the project is ambiguous or needs additional information, open **Complete project setup** and select the app entry point and build metadata. A generated manifest uses iOS 16.0 as its default deployment target and a `com.example` bundle identifier; replace that placeholder before distribution.

The automatic generator detects Swift files, a conventional `@main` app entry point, common Apple framework imports, and the project name. It writes a single executable target. This is a starter build graph, not an Xcode project importer. It does not resolve SwiftPM dependencies, run package plugins/macros, compile asset catalogs or storyboards, or infer complex multi-target projects. Those projects still need host preparation or manual configuration.

## GitHub

The GitHub workspace uses a compact repository picker with account management in a separate sheet. Public repositories can be imported without connecting an account. Private repositories and account repository lists use a fine-grained personal access token stored in the iOS Keychain.

## Preview

The **Preview** tab is a separate canvas workspace. It includes compact controls
for System/Light/Dark appearance, portrait/landscape viewport layout, and
full-screen presentation.

The canvas UI is integrated, but a SwiftUI rendering runtime is not connected yet.
The current compiler engine does not expose the Xcode preview runtime, SourceKit,
REPL, or JIT support needed to execute arbitrary project views in-process. The
separate preview backend is documented in docs/preview-canvas.md.

Preview does not invoke the IPA builder, link an app, or package an IPA.

## App icons

Choose an image from Photos or Files. The builder previews the selection and keeps it saved on the device between launches. Reset returns to the project's existing icon.

The selected PNG files and matching CFBundleIcons / CFBundlePrimaryIcon
entries are embedded in the generated app bundle.

All generated IPAs are unsigned. Signing and installation remain a separate step.
