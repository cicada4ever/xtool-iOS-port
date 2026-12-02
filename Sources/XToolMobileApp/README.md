# XTool Mobile

XTool Mobile keeps IPA creation, project setup, and interface inspection in separate workspaces.

## Build

1. Import a project from GitHub or Files.
2. XTool checks for xtool-mobile.json. If it is missing, XTool tries to generate it from a single detected Swift app entry point.
3. If the project has multiple possible app entry points or needs more information, choose **Complete project setup** and fill in the highlighted fields.
4. Tap **Build IPA**.
5. Export the unsigned IPA when the build finishes.

The automatic generator detects Swift files, a conventional @main app entry point, common Apple framework imports, and the project name. It writes a single executable target and uses iOS 16.0 as the default deployment target. The suggested bundle identifier starts with com.example; review and replace it before distribution.

This is a starter build graph, not an Xcode project importer. It does not resolve SwiftPM dependencies, run package plugins/macros, compile asset catalogs or storyboards, or infer complex multi-target projects. Those projects still need host preparation or manual configuration.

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
