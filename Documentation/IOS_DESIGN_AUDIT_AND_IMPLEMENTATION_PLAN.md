# XTool iOS — Application-Wide UI Audit and Implementation Plan

**Branch:** `main`  
**Baseline:** iOS 16 minimum deployment target; iOS 18 modern SwiftUI `Tab` API; iOS 26 Liquid Glass enhancements with native fallback.  
**Status:** Initial application-wide source implementation pass committed. iOS build, simulator/device screenshots, and iOS 26 tab-transition verification are still pending.

## 1. Product direction

XTool should behave and feel like one coherent native iOS application, not a set of independently styled screens. System navigation and controls take priority over custom replicas. Content uses native grouped backgrounds and standard list/form hierarchy. Liquid Glass is reserved for the navigation/control layer and only used where it improves focus or continuity.

Core requirements:
- Keep the existing product behavior: project creation/import, source refresh, build, logs, build history, icon editing, settings, authentication and export.
- Preserve project data, source files, build artifacts, GitHub checkout metadata and Keychain credentials.
- Use system controls and semantic/adaptive colors. Do not create fake system controls or paint over native bars.
- Preserve iOS 16 compatibility. Gate iOS 18 and iOS 26 APIs and keep older-system behavior functional.
- Give every visible control a meaningful action, disabled/loading/error states where relevant, and an accessible label.

## 2. Screen and page inventory

### A. Main navigation shell
**Current:** Three tabs (Project, Appearance, Build), each with a separate `NavigationStack` and repeated toolbar composition.

**Plan:**
- Use the native `TabView` as the top-level section switcher and preserve its system tab-bar behavior.
- Consolidate the three root tabs under one shared navigation shell so the navigation title and common toolbar have one stable owner. The current root tabs do not push independent detail routes; secondary flows already use their own modal navigation stacks.
- Keep the current title hierarchy: Projects, Appearance and Build; use an inline title only for temporary gated/secondary states.
- Define one reusable toolbar composition and shared action identities.
- Keep one shared native `ToolbarItemGroup` in the shared `NavigationStack`. Preserve the same menu action and placement across tabs; tab-specific actions update in that same toolbar group.
- On iOS 26, rely first on the system's native toolbar grouping, scroll-edge behavior and navigation-transition morphing. Do not draw a custom glass toolbar or add a second glass layer to system toolbar buttons.
- Use `GlassEffectContainer`, `glassEffectID` and `matchedGeometry` only for custom glass views outside system navigation, when no native toolbar/tab component can provide the needed effect.
- Tab selection is not the same as a pushed navigation transition; verify the actual cross-tab toolbar update on iOS 26 hardware and do not claim a matched morph unless it is observed. Keep tab selection native and do not add a competing custom transition.
- For iOS 16–25, use the same item ordering and semantic actions with native toolbar/button styling and no unsupported glass APIs.

### B. Projects tab
**Pages/states:** Projects grid, Projects list, empty library, project card/row, New Project sheet, delete confirmation.

**Controls and actions:**
- Leading screen title and trailing shared More menu; plus action on the Projects tab.
- Grid/list selection persists through the existing settings preference.
- Project card/row opens that project.
- List-row trailing swipe Delete and context-menu Delete both lead to the same destructive confirmation. Keep destructive action explicit.
- Empty state explains the next action and its Create Project button opens the creation sheet.
- New Project: application name, optional description, Photos and Files icon selection, source type picker (GitHub/Files), Cancel and Create.
- Maintain clear loading/error states for icon preparation/import. Do not delete project data from a styling pass.

**Design:** Native grouped/list content with consistent project icon sizing, text hierarchy, row insets, separators and grid spacing. Avoid nested oversized cards and custom faux navigation controls.

### C. Appearance tab
**Pages/states:** Appearance root, Application Details, Version sheet, App Icons, icon-slot preparation/error states.

**Controls and actions:**
- Application name field.
- Version row opens a native version-selection sheet with Major/Minor/Patch pickers, Cancel and Confirm.
- Default, Dark and Tinted icon slots each expose Photos, Files and Reset actions.
- Keep build-time disabled states and per-slot progress/error feedback.

**Design:** Keep only Application Details and App Icons. Use consistent section headings, icon previews, button sizing, row spacing and native picker/sheet presentation. Use the same icon-slot structure for all variants.

### D. Build tab
**Pages/states:** Build root, project/build environment, source control, build progress, build output, build log, previous build report, build history.

**Controls and actions:**
- Selected-project summary and project configuration action.
- Build environment status with semantic state, text and progress.
- GitHub projects: show the latest commit message, short hash, date, repository and branch; Refresh Source uses the existing incremental synchronization engine.
- Build IPA action with a normal native prominent style, consistent height and predictable placement.
- During a build: progress, current phase, completed/total steps and Cancel Build.
- Output: readiness state, artifact filename and Export IPA action.
- Build History navigates to the selected project's build records.
- Build Log provides Clear visible log and Previous report where available.

**Design:** Use a clear order: selected project/environment → source status/refresh → primary Build action/progress → Output → History → Logs. Make primary and secondary actions visually distinct without oversized decorative containers. Remove redundant symbols from the two main Build/Output call-to-action labels, but keep meaningful status icons where they add information.

### E. GitHub repository import
**Pages/states:** Choose Repository, repository loading/empty/error states, account connection sheet, connected account state.

**Controls and actions:**
- Repository URL/owner-name field and optional branch entry or branch picker.
- Native searchable repository list; selecting a repository updates branch selection.
- Repository list refresh.
- Leading account control and trailing Done action in the sheet navigation bar.
- Bottom Import Project action, progress and Cancel import.
- Connect GitHub Account action when disconnected; connected account view shows identity and Sign Out.
- Personal access token SecureField, Connect GitHub, loading and error feedback.

**Design:** Standard Form sections and system search; no custom card stack around fields or repository rows. Consistent row heights, selection indicator alignment, separators and safe-area inset for the import action. Account sheet must use the same type, spacing, button hierarchy and navigation conventions as other sheets.

### F. Project Configuration
**Pages/states:** Project Configuration, scanning, selectable/detected entry point, validation error, saving.

**Controls and actions:**
- App name, bundle identifier, deployment target.
- Entry-point or source-file picker.
- App target name and detected Swift-file count.
- Package detection/explanation when applicable.
- Cancel and Save, with Save disabled during scanning/saving or invalid input.

**Design:** Native Form hierarchy with compact explanatory footers, predictable field keyboard types, readable validation text and no custom card treatment.

### G. Settings
**Pages/states:** Settings root and confirmation/success/error states.

**Controls and actions:**
- Interface appearance: System/Light/Dark picker.
- Default project layout: Grid/List picker.
- Saved-project count and storage usage.
- Clear compiler caches.
- Delete all saved builds with explicit confirmation and a clear explanation that source folders remain.
- GitHub account navigation.
- About: app version/build and project links.

**Design:** Use native grouped Form conventions, semantic status text and consistent destructive-action grouping. Make storage consequences unambiguous. Fix unsafe hard-coded URL construction while preserving the destinations.

### H. Build History and Build Detail
**Pages/states:** Build list, empty history, build detail, loading, artifacts, notes, log.

**Controls and actions:**
- Each build row opens details and shows build status/artifact count.
- Build detail has Done, Copy log, build-note editor, Save note, and artifact export actions.
- Empty state explains where builds will appear.

**Design:** Standard list rows and grouped note/artifact sections. Replace the oversized split black log/editor composition with a responsive hierarchy that works on small iPhones, landscape and iPad while retaining monospaced selectable logs.

### I. Previous Build Report
**Pages/states:** Previous report viewer and no-report state.

**Controls and actions:** Scrollable/selectable report, Share report when present, Done.

**Design:** Native navigation sheet, readable monospaced log text and proper empty state.

### J. Shared transient UI
Audit and unify all file importers, photo pickers, sheets, menus, context menus, alerts, confirmation dialogs, loading indicators, errors, disabled controls and success states. Check dismissal, cancellation, keyboard behavior and safe-area interaction.

## 3. Unified visual system

### Navigation and transitions
- One shared root navigation owner for the three top-level tabs; modal subflows keep independent `NavigationStack` instances.
- Reusable toolbar actions with shared labels, placements, accessibility and animation identity.
- iOS 26: use the native `NavigationStack` toolbar behavior and native TabView. Only custom, non-system glass views should use `GlassEffectContainer`, stable IDs and matched/materialize transitions.
- Keep system-native transitions and avoid custom view movement that competes with system navigation.
- Earlier iOS: identical toolbar semantics and layout using supported native styles, without Liquid Glass.

### Content and controls
- Native `Form`, `List`, `Picker`, `Menu`, `TextField`, `SecureField`, `PhotosPicker`, `ProgressView`, `ShareLink`, `sheet`, `alert` and `confirmationDialog` where they fit.
- One primary action style, one secondary action style, one destructive action convention and one disabled/loading treatment.
- Standardize leading/trailing alignment, minimum interactive hit areas, control heights, row spacing, icon size and typography hierarchy.
- Prefer native separators and grouped system surfaces over hand-built card borders, nested panels and gradients.

### Color, materials and typography
- Semantic adaptive colors; support Light, Dark and live appearance changes.
- One consistent tint; use status colors only for status and never as the only signal.
- Liquid Glass only for the navigation/control layer on iOS 26. Content uses standard system/grouped surfaces.
- Avoid arbitrary custom font sizes/weights where standard text styles work; preserve Dynamic Type.

### Accessibility and device adaptation
- VoiceOver labels/hints/traits and logical reading order for all interactive elements.
- Dynamic Type, Reduce Motion, Reduce Transparency, Increase Contrast, Bold Text and Button Shapes.
- Keyboard dismissal/focus, hardware keyboard support and no controls hidden behind keyboard or safe areas.
- iPhone portrait and landscape; iPad adaptive layout and appropriate navigation/sidebar behavior where justified.
- 44-point touch targets as an engineering target; verify actual interactive bounds after layout.

## 4. Implementation order

1. **Shared navigation architecture:** consolidate the root navigation shell, preserve native TabView behavior, implement shared toolbar component and iOS 26 morphing IDs with fallbacks.
2. **Design tokens/reusable components:** typography, semantic colors, section/layout conventions, button styles, toolbar actions, empty/loading/error states.
3. **Projects and creation:** grid/list consistency, cards/rows, swipe/context deletion, empty state and creation sheet.
4. **Appearance:** application details, version sheet, icon slots and selection actions.
5. **Build:** environment/project summary, source-control/commit/refresh section, build action/progress, output and log.
6. **GitHub:** repository picker, list/search/branch selection, import progress, account/token sheet.
7. **Settings and supporting pages:** storage, build history/detail, previous report, project configuration, confirmations and importers.
8. **Application-wide QA pass:** button audit, alignment, spacing, color/material usage, accessibility, light/dark, keyboard, orientation and responsive layouts.
9. **Regression/build verification:** compile against the package's iOS 16 deployment baseline; verify iOS 18 tabs and iOS 26 glass/morph paths; run available tests and report anything not executable in this environment.

## 5. Safety and scope

- UI-only refactors must not change compiler/build logic, signing, IPA packaging, GitHub synchronization algorithms, Keychain access or project-store schema.
- Do not remove project files or caches as part of a visual cleanup.
- Keep project-library persistence and per-project recovery metadata intact.
- Preserve existing public behavior of every action. If an action is ambiguous, inspect its call path before changing it.
- Each implementation stage should be small enough to isolate compile failures. Re-fetch changed source before each GitHub edit and verify the resulting branch head.
- Do not claim a build, simulator run, device inspection or animation verification unless actually performed.

## 6. Apple documentation basis

The design choices above follow current Apple guidance:
- Liquid Glass is the functional/navigation layer, not a general content-card material.
- Standard system components adopt the new visual language automatically; custom glass should be restrained.
- `GlassEffectContainer`, `glassEffectID` and `GlassEffectTransition` coordinate morphing effects.
- Tab bars are for top-level navigation; toolbars are for actions within the current section.
- The app's iOS 16 minimum requires availability gating for modern Tab APIs and iOS 26 Liquid Glass APIs.

References:
- https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass
- https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views
- https://developer.apple.com/documentation/swiftui/glasseffectcontainer
- https://developer.apple.com/documentation/swiftui/glasseffecttransition
- https://developer.apple.com/design/human-interface-guidelines/materials
- https://developer.apple.com/design/human-interface-guidelines/tab-bars


## 7. Implementation pass committed

The following source changes have been made on `main` after the plan was committed:

- Main workspace now has one shared `NavigationStack`, with the native `TabView` inside it. Projects, Appearance and Build use one dynamic navigation title and one shared toolbar owner.
- Shared toolbar controls use native system toolbar styles. No custom glass is applied to system toolbar items. Programmatic tab changes animate; actual iOS 26 cross-tab toolbar behavior remains a device-verification item.
- Project creation actions, project grid/list surfaces and touch targets were standardized. The list uses the native inset-grouped list presentation. The list's swipe-to-delete and context-menu delete continue to use the existing confirmation.
- Appearance remains limited to Application Details and App Icons. Icon source buttons use standard bordered controls rather than custom content-layer glass. The version sheet uses Cancel/Done actions and a 44-point version row.
- GitHub account was converted from nested custom cards into a native Form with connected/disconnected, token, security and error states. Repository selection remains a native Form with search, branch picker, selectable rows and a regular-size import action.
- Build project and environment information are separate sections. Build and Export actions use regular native prominent button styles. Build logs and build-detail logs now use semantic adaptive surfaces and system text colors instead of fixed black panels and RGB text colors.
- Settings now has a Done action, native settings sections and a safe conditional link construction. Build History uses a native NavigationLink push into Build Detail instead of presenting a second sheet. Build Detail uses grouped sections for logs, notes and artifacts.
- System sheet flows continue to use their own NavigationStacks where a separate modal navigation context is required.
- Project-store, compiler, build, GitHub synchronization and Keychain logic were not intentionally changed in this UI sweep.

### Source-level review completed

A final pattern review of all 14 `Sources/XToolMobileApp` Swift files found no custom Liquid Glass modifiers or manually created glass surfaces, no fixed RGB text palettes in the reviewed UI files, and no force-unwrapped URL construction in the reviewed UI files. This is a textual source review, not a compiler or accessibility audit.

### Verification still required

- Compile with the project package's iOS 16 deployment baseline.
- Test iOS 16/17 legacy tabs, iOS 18+ modern tabs, and iOS 26 native Liquid Glass toolbar behavior.
- Verify tab switching visually on iOS 26; a shared NavigationStack/toolbar is implemented, but a tab-selection change must not be described as a matched-geometry morph until observed.
- Test iPhone portrait/landscape, iPad, large Dynamic Type, VoiceOver, Light/Dark appearance, keyboard/safe areas, loading/error/empty flows and destructive confirmations.
- Smoke-test project persistence, GitHub incremental refresh, build, build history and IPA export to confirm that UI changes did not alter those workflows.
