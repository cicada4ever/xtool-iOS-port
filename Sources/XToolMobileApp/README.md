# XTool Mobile — IPA Builder

The iOS app is intentionally focused on one job: build an unsigned iOS IPA from a prepared project.

## Use

1. Import a repository from GitHub or choose a project folder in Files.
2. Confirm that the project contains `xtool-mobile.json`.
3. Tap **Build IPA**.
4. When the build finishes, tap **Export IPA** and save or share the file.

The app automatically loads its embedded compiler engine and bundled iOS SDK/runtime. There are no source-editor, assistant, project-management, or developer-probe screens.

## App icons

Before building, choose an icon from Photos or Files, or select one of the built-in XTool, Terminal, and Source presets. The builder previews the selection and keeps it saved on the device between launches. Reset returns to the project's existing icon.

Images are center-cropped to a square and rendered as opaque PNGs at 120, 180, 76, 152, 167, and 1024 pixels. Transparent image areas are flattened to black. The selected PNG files and the matching `CFBundleIcons` / `CFBundlePrimaryIcon` entries are embedded in the generated app bundle, so iOS can display the chosen icon after installation.

## Project requirements

The on-device builder consumes the declarative `xtool-mobile.json` build graph. A normal SwiftPM `Package.swift` by itself is not enough. Projects with SwiftPM dependencies must first be prepared on a compatible host using `scripts/prepare-mobile-project.py`.

The build engine, compiler bridge, linker, runtime extraction, GitHub snapshot importer, and unsigned IPA packager remain the existing implementations. The app UI does not modify their build behavior.

All generated IPAs are unsigned. Signing and installation remain a separate step.
