# XTool Mobile

XTool Mobile is a native iPhone workspace for keeping Swift app projects,
customizing their appearance, inspecting SwiftUI source, and building unsigned
IPAs.

## Workspace

The app has three tabs:

- **Project** — a saved project library with grid and list layouts.
- **Appearance** — source preview, app name, version, and optional icon variants.
- **Build** — project configuration, build environment, log, artifacts, and history.

The three-dot menu contains GitHub account setup and Settings. Settings controls
system/light/dark appearance, project layout, cache cleanup, saved-build cleanup,
the full app-data reset, and application information. Its storage readout includes
Documents, Library support data (including the downloaded SDK/runtime), and
temporary files rather than only the folders represented by the currently loaded
project list. The meter sums allocated on-disk file sizes where the filesystem
provides them and falls back to regular file size when it does not.

The **Clear compiler caches** action preserves source, saved builds, and the
SDK/runtime. **Delete all saved builds** removes build folders and their logs,
notes, and artifacts. **Delete all documents & data** is separately confirmed
and removes projects, source, builds, the downloaded runtime, preferences,
temporary files, and XTool's saved GitHub Keychain credentials; the installed
XTool app remains.

The project library remembers each application's source, name, description,
repository and branch, icon variants, and build history. Project source and
metadata are stored under Documents/Projects in UUID-named folders. On load,
XTool rebuilds sandbox paths from those stable folder identifiers instead of
relying only on an absolute path from an earlier app container. Each build is
saved in its own Builds/Build #n folder with a log, optional note, and exported
artifacts.
Opening a saved GitHub project refreshes it before the next build. Existing local
changes are protected by the GitHub snapshot conflict checks; a conflict stops
the refresh instead of silently overwriting local work.

## Creating projects

Choose **New project**, enter an application name and optional description,
select GitHub or Files, and optionally choose a project icon. The imported
source is placed in the app's managed project library. GitHub imports are moved
into the managed project source folder after the repository import completes.

Files and GitHub imports are accepted when the folder contains a valid XTool mobile manifest, `Package.swift`, or discoverable supported source files; an `xtool-mobile.json` file is not required. Public GitHub repositories, private repositories and folders from Files all use the same scanner after import. Public repositories do not require connecting a GitHub account.

When a valid root-level `xtool-mobile.json` exists, XTool validates and uses it. If it is missing or invalid, the Project Configuration editor opens automatically. It scans Swift, C, Objective-C and Objective-C++ sources, detects likely app entry points and framework imports, and suggests resource files from conventional folders. The editor pre-fills the project name, bundle identifier, deployment target, target name, entry point, source paths, frameworks, resources, header search folders and an existing `Info.plist` when present. You can edit these values in text fields, add paths or frameworks the scanner missed, and save the generated `xtool-mobile.json` at the project root.

The scanner recognizes Swift `@main` / `@UIApplicationMain`, `main.swift`, native `main()` functions and manually selected real SwiftUI root Views. If it creates a wrapper, that wrapper launches the selected view; it never generates a generic placeholder screen. Multiple detected app entry points require an explicit choice. Before saving, XTool checks the bundle ID, deployment target, target name, entry point, source/header/resource paths, framework names and optional plist. A missing file or invalid plist keeps the configuration from being saved.

This remains a single-target starter configuration, not a universal Xcode build-system importer. XTool does not parse Xcode project/workspace build phases or infer multi-target graphs, and it does not resolve arbitrary SwiftPM dependencies or run package plugins/macros on-device. Asset catalogs, storyboards and XIBs require host-side compilation. Setup displays compatibility warnings when it detects these cases. Such projects need host preparation or a manually completed build graph; saving the template does not guarantee that unsupported build steps have been supplied.

## Appearance and icons

The Appearance tab shows discovered SwiftUI view bodies in a device frame.
Use the device menu for iPhone portrait, iPhone landscape, or iPad layout, and
the appearance menu for System, Light, or Dark.

There are three optional icon slots: Default, Dark, and Tinted. Each slot is
stored separately per project. The default PNGs become the primary app icon.
Dark and Tinted PNGs are packaged as alternate icon choices. Automatic Home
Screen switching based on appearance still requires compiled asset-catalog
support; these alternates are not claimed to switch automatically.

## Source preview limitations

The built-in source preview is a lightweight UI renderer. It discovers common
SwiftUI view declarations and renders a subset of containers, text, images,
controls, menus, tabs, and shapes. It can show several view declarations from
the same project without producing an IPA.

It does not compile or execute the application's Swift code. Buttons and state
are illustrative, custom view types are approximated, and app-specific logic,
navigation destinations, data, and runtime behavior are not reproduced. Treat
it as a visual source inspector, not as a running app.

For a genuine native SwiftUI preview without packaging an IPA, see the separate
Peek project: https://github.com/kimikr/peek . Peek compiles a preview dynamic
library on a paired Linux host and loads it in a dedicated iPhone host app.
This avoids the IPA packaging/install loop but still compiles the changed code.
It requires an iOS 17+ host app, a paired Linux machine with the Darwin Swift SDK,
and a matching signing certificate. It is not currently integrated into XTool.

## GitHub

Public repositories can be imported without connecting an account. Private
repositories and account repository lists use a fine-grained GitHub token stored
in the iOS Keychain. Saved GitHub projects retain their repository and branch and
are refreshed before each new build.

## Builds

Builds are unsigned. The Build tab shows the combined project/build environment
status, a larger AMOLED log with colored diagnostics and automatic scrolling,
build history, and export controls. The Build IPA action is at the bottom of the
Build screen content rather than pinned over the interface.

Signing and installation remain separate from this build pipeline.

## Background operations

GitHub repository imports and IPA builds use iOS continuous background processing
on iOS 26 and later. The packaged app declares the Background Processing mode
and its permitted task identifier. XTool starts the work from the user's action, reports progress
to the system, and exposes the running operation through the system Live Activity.
The Live Activity can be used to monitor or cancel the operation.

On iOS 16 through iOS 25, XTool requests UIKit's finite background execution
grace period. That fallback can help a short operation finish, but iOS may suspend
the app before a long import or build completes.

Background execution is not an exemption from iOS resource limits. The system
can end a continuous task under resource pressure, and force-quitting XTool from
the app switcher cancels the operation. Build logs and build checkpoints remain
available for diagnosis, but interrupted compiler jobs are not automatically
resumed from the exact instruction where they stopped.


### App update identity

The Settings → About section displays the installed bundle identifier, and
the IPA packaging script prints the identifier it writes into Info.plist.
Keep the bundle identifier identical for every update IPA. The script defaults
to `sh.xtool.mobile`, but an explicitly supplied `BUNDLE_ID` overrides that
default. Apple defines `CFBundleIdentifier` as the unique identifier of a
bundle; a build with a different identifier is a different app identity and
does not share the original app's private project container.
