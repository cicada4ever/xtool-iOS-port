# XTool Mobile — UI/UX and Engineering Conformance Audit

**Date:** 2026-12-01  
**Branch audited:** `main`  
**Basis:** `iOS App Development — Ultimate Native Design & Engineering Instructions.md` supplied with this task, plus the Apple documentation cited in the report.

## Verification limits

The repository's `Sources/XToolMobileApp/` UI, relevant project/SDK/build-facing support, generated IPA metadata, packaging script, and test tree were inspected. The local Apple Developer Documentation Offline Archive was not present in the repository tree or the supplied workspace. Live Apple documentation was consulted for the size-class, navigation, privacy-manifest, and required-reason findings below.

No Xcode build, simulator run, device run, UI test, Accessibility Inspector pass, SF Symbols app validation, or visual inspection was performed. Per the project constraints, no build or workflow was triggered. Findings marked **unverified** must not be treated as compile- or device-confirmed.

## Executive summary

The app is already a genuine SwiftUI/UIKit application. It uses native `NavigationStack`, toolbars in compact layouts, sheets, `Form`, `Picker`, `Button`, `Menu`, `TextField`, `List`, and UIKit's native document picker. It does not draw fake iOS switches, keyboards, system dialogs, or Control Center elements. It also uses semantic system backgrounds and does not force Dark Mode.

The major gaps are not reasons to replace the editor or compiler. They are landscape composition, accessibility sizing, a missing app-wide design layer, localization/previews/testing, and privacy metadata. Several of these need careful work because the current workspace state and compiler actions are tightly coupled to the view hierarchy.

## Findings

### High priority

#### 1. Landscape is enabled in the IPA but does not have its own workspace composition

**Files:** `Sources/XToolMobileApp/XToolMobileApp.swift`, `scripts/package-mobile-app.sh`

The packager declares portrait and both landscape orientations for iPhone, plus portrait upside-down and both landscapes for iPad. The SwiftUI workspace has only two branches: `compactWorkspace` and `regularWorkspace`. `isCompactLayout` becomes true when either size class is compact, so a compact-height landscape environment receives the same editor-tabs-above-editor composition used in compact layouts rather than a purpose-designed side-by-side layout.

This does not meet Section H.1's requirement that landscape be structurally designed, not merely the compact/portrait workspace placed in a landscape window. The size-class values can change with orientation and multitasking, so layout needs to be based on available space and tested at runtime.

**Not changed:** a proper landscape layout needs a coordinated decision for the navigator, editor/split editor, inspector, console, navigation actions, keyboard, and safe areas. Replacing those structures without running the app could break editing or hide essential IDE actions. This should be a dedicated UI change followed by device verification.

#### 2. Touch targets and Dynamic Type are inconsistent

**Files:** `Sources/XToolMobileApp/XToolMobileApp.swift`, `IDEProjectToolsView.swift`, `IDEProjectManagerView.swift`, `IDECodexChat.swift`, `IDEWindowsToolsView.swift`

The compact layout enlarges several controls, but the regular workspace still contains 30–32 point toolbar controls and a 7 point splitter. The instruction set calls for at least 44 × 44 pt interaction targets. The splitter has a VoiceOver adjustable action, but its direct drag target remains narrow.

The UIKit code editor uses `UIFontMetrics` and `adjustsFontForContentSizeCategory`, which is good. Much of the surrounding SwiftUI UI still specifies fixed sizes through `Font.system(size:)`, including project labels, editor tabs, status text, console output, and code previews. Several containing rows and bars also have fixed heights. The rest of the IDE has not been shown to reflow at the largest Dynamic Type sizes.

**Not changed:** globally enlarging every toolbar and row could cause the multi-pane IDE to overflow or change its usable workspace. It needs a layout pass and accessibility-size testing rather than a blanket substitution.

#### 3. The view and service layer is too concentrated

**Files:** `XToolMobileApp.swift` (about 1,800 lines), `IDEGitHub.swift` (about 1,200 lines), `IDEProjectToolsView.swift` (about 530 lines), `IDECodexChat.swift` (about 480 lines)

The main IDE screen owns many independent state values and contains navigation, file operations, build orchestration, diagnostics, editor coordination, and presentation. GitHub and Codex files combine UI and network/service responsibilities. Validation and side effects are not consistently isolated behind injected service protocols or view models. This conflicts with Sections O.1 and O.2 and makes future visual changes riskier than they need to be.

**Not changed:** moving this logic is a substantial refactor. It could affect file save ordering, build interruption recovery, GitHub conflict handling, Codex review/apply/undo, and split-editor state. It should be separated into small behavior-preserving steps with regression tests.

#### 4. GitHub working-tree scans and pushes can block the UI actor

**File:** `Sources/XToolMobileApp/IDEGitHub.swift`

`IDEGitHubClient` is `@MainActor`. The local change scan and push path perform synchronous directory enumeration and `Data(contentsOf:)` reads in that actor context. The push path accumulates local file data in memory before uploading it. Although the code enforces repository limits, the allowed snapshot can still be large. This creates a risk of UI stalls or memory pressure, contrary to Sections O.2 and O.8.

**Not changed:** moving the filesystem scan and blob preparation off the main actor requires concurrency-safe model boundaries and cancellation/error handling. I have not changed this path without a build and performance test.

#### 5. Required-reason privacy metadata is missing from the app package

**Files:** `Package.swift`, `scripts/package-mobile-app.sh`, `Sources/XToolMobileApp/IDEProjectManagerView.swift`, `IDECodexChat.swift`, `IDEGitHub.swift`

No `PrivacyInfo.xcprivacy` file is present in the repository tree, and the manual IPA packager does not copy one into the app bundle.

The app uses `@AppStorage` for app-local settings (the UserDefaults required-reason API category). The project manager also reads `contentModificationDateKey` for project directories in the app's Documents container (the file-timestamp required-reason category). Apple's documentation lists the UserDefaults reason `CA92.1` for app-only defaults and the file-metadata reason `C617.1` for metadata inside the app container. Other file-picker-granted directory access may need a separate reason if the corresponding covered APIs are used.

The app also explicitly shares selected source files and prompts with a user-configured Codex host. That data flow needs an accurate privacy/data-collection assessment; an empty manifest must not be used to conceal it.

**Not changed:** a manifest must reflect the real API use and data flow, including linked components. I did not invent a complete collection declaration without a full SDK/dependency and retention review.

### Medium priority

#### 6. There is no shared design-system layer

There is no common design-token layer for semantic color roles, typography roles, spacing, or shapes. Layout uses many unrelated inline spacing, fixed frame, and corner-radius values. Semantic `systemBackground` and `secondarySystemBackground` colors are used correctly in many places, but cyan is used as a repeated brand/highlight color alongside `Color.accentColor`; no single app accent is defined in an asset catalog.

#### 7. App icon, localization, and previews are absent

The repository has no `Assets.xcassets`, `AppIcon`, `AccentColor` asset, or String Catalog (`Localizable.xcstrings`). The manual packager copies the executable and toolchain artifacts and generates an Info.plist, but does not copy app-icon assets or a privacy manifest. User-facing strings are authored directly in the Swift views. No `#Preview` declarations were found in the app UI source files.

These are direct gaps against Sections I, N, O.1, and Q. They are not fixed by adding decorative assets; the assets must actually be included in the generated IPA.

#### 8. Wide-layout navigation is custom rather than system split navigation

The compact workspace uses `NavigationStack` and native sheets. The wide workspace builds a three-pane IDE from `HStack`, custom panel visibility, and drag splitters rather than `NavigationSplitView`. This is not a fake system navigation bar; it is an IDE-specific workspace. The tradeoff is that system split-view behavior, accessibility, and size adaptation are now the app's responsibility.

The custom splitter is necessary for the independently resizable bottom console together with the navigator and inspector; that reason is now documented in code. The editor also intentionally uses native `UITextView` instead of `TextEditor` because the IDE needs syntax highlighting, a line-number gutter, selection control, and editor-specific keyboard accessory actions.

#### 9. SF Symbol availability remains unverified

Symbols are specified by string in `Image(systemName:)`. The exact names and their availability on the iOS 16 deployment baseline were not verified in the SF Symbols app or an Xcode build. No symbol names were changed by guesswork.

#### 10. UI test and accessibility verification coverage is missing

The test tree contains compiler/project pipeline tests, but no XCUITest target or app-screen UI tests. No automated UI tests, VoiceOver pass, Increase Contrast, Reduce Transparency, Reduce Motion, RTL, offline, or largest-Dynamic-Type checks were found or run. No custom app animations were found that would justify claiming Reduce Motion is already covered; the system sheets and controls still need manual accessibility verification.

## Existing behavior worth preserving

- The app no longer forces a dark-only appearance; it uses semantic system backgrounds in many views.
- Compact navigation uses system toolbars, `NavigationStack`, and native sheets.
- The editor is a real UIKit text view, not a web editor or a fake keyboard.
- Export uses the native `UIDocumentPickerViewController` export flow.
- Destructive project/build actions use confirmation or undo paths.
- GitHub and Codex credentials are stored through Keychain rather than plaintext app preferences.
- The package's minimum deployment target is iOS 16.0, so newer APIs must be availability-gated and have a fallback.

## Safe, isolated changes applied in this audit

- Replaced the editor view's unreachable storyboard/coder `fatalError` path with a failable nil return; the app creates this view programmatically.
- Added a guard before passing the Codex thread identifier into a request.
- Removed force-unwrapped GitHub URL creation and made the imported-project Documents lookup handle an unavailable directory.
- Updated the assistant setup-guide link to this fork's current `main` documentation.
- Preserved the split-editor selection when a compact size class hides the secondary pane, so a wider layout can restore it.
- Added accessible labels to icon-only workspace toolbar actions and the project-actions menu; hid a purely decorative connection-banner image from VoiceOver.
- Documented why the native UIKit editor and the custom IDE splitter are used.

No compiler, build graph, packaging logic, signing behavior, project file mutation, or workflow configuration was changed by this audit.

## Verification tags

- **[verified: apple-docs]** SwiftUI size classes represent available space and vary with device, orientation, and iPad multitasking. The app must respond to runtime size-class changes.
- **[verified: apple-docs]** `NavigationSplitView` supports two- and three-column navigation patterns.
- **[verified: apple-docs]** UserDefaults and file-timestamp required-reason APIs need declarations in `PrivacyInfo.xcprivacy` when used, with approved reasons matching the actual use.
- **[unverified]** The iPhone and iPad landscape layout behavior on physical devices, because no simulator or device run was performed.
- **[unverified]** The updated Swift code compiles and the exact SF Symbol set is available on the minimum OS, because no build or SF Symbols app validation was performed.
- **[unverified]** App Store privacy collection declarations, including how the user-configured Codex host retains or processes selected files.

## Manual verification checklist before calling the UI work complete

- Check every screen in portrait and landscape on a small iPhone, a large iPhone, and iPad.
- Rotate while editing with dirty files, a selected tab, split editor enabled, Find & Replace open, and a sheet presented; confirm text, selection, scroll position, focus, and navigation survive.
- Test landscape with the keyboard open and with the largest Dynamic Type setting.
- Verify at least 44 × 44 pt targets, VoiceOver names/reading order, Voice Control, Switch Control, Increase Contrast, Reduce Transparency, Reduce Motion, and RTL.
- Test Light/Dark appearance, low memory, background/foreground interruption, offline and slow network, GitHub conflicts, Codex cancellation, build cancellation, and IPA export.
- Verify every SF Symbol against the installed SF Symbols app and the iOS 16 deployment target.
- Build with the configured Xcode version, resolve compiler warnings, run unit and UI tests, inspect the actual IPA contents, and visually inspect the running app.

**Conclusion:** the current app has a solid native foundation, but it does not yet satisfy the complete uploaded standard. The landscape, accessibility, privacy, design-system, icon/localization, and test gaps should be treated as remaining work. The existing editor/build/compiler functionality was preserved rather than replaced by a risky broad UI refactor.


## Follow-up: project persistence, storage, and configuration import — 2026-12-15

This follow-up applies the same native iOS standards to the project library and Settings. It is a source-level review only; no Xcode build, Simulator/device run, UI test, VoiceOver pass, or visual inspection was performed.

### Changes

- The project library now reconstructs its container, source, and icon paths from each project's stable UUID folder under Documents. It no longer drops an indexed project only because its stored absolute sandbox path is stale. Per-project metadata recovery uses the folder currently being scanned.
- The Settings storage readout now recursively measures the app's Documents, Library, and temporary directories, including hidden files. This includes the extracted SDK/runtime in Application Support and app preferences in Library. Enumeration and file-metadata failures are reported rather than converted into a zero-byte result.
- **Clear compiler caches** removes per-project module/binary caches, the app Caches directory, and temporary files while retaining project source, saved builds, and the SDK/runtime.
- **Delete all saved builds** removes build folders, logs, notes, and artifacts while retaining project source.
- **Delete all documents & data** is a separately confirmed destructive action. It removes Documents, Library, and temporary data; resets app preferences; and removes Keychain generic-password credentials stored under the app's XToolIDE service. The installed app bundle is not removed.
- Files imports are now saved to the project library before XTool configuration is required. Opening the project attempts automatic xtool-mobile.json generation; when discovery needs a choice, the existing native configuration form is presented. The form writes the manifest on Save.
- A project-library read failure now has its own error state and Retry action instead of looking like a genuinely empty library.

### Apple documentation basis

**[verified: apple-docs]** Apple's *Using the file system effectively* guidance distinguishes user-managed files in Documents, app support files in Application Support, and regenerable/purgeable data in Caches and the temporary directory. The updated storage measurement includes all three relevant sandbox areas (Documents, Library, and temporary); cleanup preserves Documents when only caches or builds are selected.

**[verified: apple-docs]** Apple's FileManager documentation describes deep directory enumeration and its error-handler behavior. The storage measurement includes hidden entries and stops with an error if enumeration or resource-value lookup fails.

### Remaining verification

- The new Swift changes have not been compiled against the iOS 16 deployment target, because an Xcode/iOS SDK toolchain is not available in the current environment.
- The storage total has not yet been compared against iOS Settings on a device containing the reported multi-gigabyte runtime.
- The project relaunch/update regression, cache deletion, full data deletion, and no-manifest import/setup flow need manual device regression testing.
- The pre-existing landscape, Dynamic Type/touch-target, accessibility, localization, design-system, app-icon, privacy-manifest, and UI-test gaps listed above remain open. This follow-up does not claim those broader issues are fixed.
- No GitHub Actions workflow was started as part of this follow-up.


### Hardening pass — December 15, 2026

A follow-up source review made these corrections:

- Storage sums each regular file's allocated on-disk size, falling back to logical file size only when allocated-size metadata is unavailable. Hidden files are included, and enumeration failures remain visible errors.
- Cache cleanup and full data deletion remove the contents of Documents, Library, Caches, and temporary storage while preserving the system-provided directory roots. This avoids invalidating directory URLs that the process or frameworks may already hold.
- Files and GitHub import validation is retained. It accepts a valid XTool mobile manifest, Package.swift, or discoverable Swift source files; the mobile manifest is not required at import time. The app is added to the managed library, then XTool generates xtool-mobile.json automatically or opens the configuration form when manual entry-point selection is needed.

**Additional Apple references:** [FileManager directory enumeration](https://developer.apple.com/documentation/foundation/filemanager/enumerator(at:includingpropertiesforkeys:options:errorhandler:)), [allocated file size](https://developer.apple.com/documentation/foundation/urlresourcevalues/totalfileallocatedsize), [allocated-size resource key](https://developer.apple.com/documentation/foundation/urlresourcekey/totalfileallocatedsizekey), and [iOS button hit regions](https://developer.apple.com/design/human-interface-guidelines/buttons). The Settings cleanup buttons use at least 44 pt height, and irreversible deletion remains behind a system confirmation dialog.

This remains a source-level verification pass; no Xcode/iOS build or device test was run.


### Update identity guardrail

Apple defines `CFBundleIdentifier` as a unique identifier for an app bundle.
The packaging script's default is `sh.xtool.mobile`, but the `BUNDLE_ID`
environment variable can override it. Settings → About now exposes the
identifier present in the installed app, and the packager prints the identifier
written into the IPA. They must match across updates. This guardrail is
important because the project migration operates inside the current app's
sandbox; it cannot read another app identity's private container.

Reference: [Apple CFBundleIdentifier documentation](https://developer.apple.com/documentation/bundleresources/information_property_list/cfbundleidentifier).
