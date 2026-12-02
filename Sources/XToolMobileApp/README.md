# XTool Mobile

XTool Mobile keeps IPA creation and interface inspection in separate workspaces.

## Build

1. Import a prepared project from GitHub or Files.
2. Confirm that it contains xtool-mobile.json.
3. Tap **Build IPA**.
4. Export the unsigned IPA when the build finishes.

The app loads its embedded compiler engine and bundled iOS SDK/runtime. The
on-device build path consumes the declared mobile project graph. SwiftPM dependency
graphs still need the existing host preparation workflow.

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

Before building, choose an icon from Photos or Files, or select one of the built-in
XTool, Terminal, and Source presets. The builder previews the selection and keeps
it saved on the device between launches. Reset returns to the project's existing
icon.

The selected PNG files and matching CFBundleIcons / CFBundlePrimaryIcon entries
are embedded in the generated app bundle.

All generated IPAs are unsigned. Signing and installation remain a separate step.
