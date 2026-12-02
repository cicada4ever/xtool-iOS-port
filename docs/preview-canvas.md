# Preview Canvas

The Preview tab is a separate workspace from the IPA Builder. It must never invoke
MobileProjectBuilder.build, link an application, or package an IPA.

## First integration

The initial canvas integration provides:

- A compact toolbar with an appearance button that cycles through System, Light,
  and Dark.
- Separate portrait and landscape viewport controls.
- A full-screen canvas presentation with the same appearance and orientation state.
- An explicit empty state while no SwiftUI rendering runtime is connected.

The orientation controls change the preview viewport's aspect ratio. They do not
force the physical device's orientation. The appearance override is scoped to the
canvas and does not change XTool's own interface appearance.

## Rendering boundary

The current on-device compiler engine exposes Swift and Clang frontend calls and
Mach-O linking. It does not provide SourceKit, a REPL, or a JIT-based SwiftUI
preview runtime. The existing mobile build graph is designed to produce a complete
application and is intentionally not reused as a preview shortcut.

The canvas UI is therefore not presented as a live renderer. Rendering actual
application code requires a separate preview backend. The preferred next
investigation is a host-assisted renderer that can:

1. Receive a selected project and preview configuration without invoking IPA
   packaging or signing.
2. Incrementally compile the selected preview target on a compatible macOS host.
3. Render the SwiftUI view under the requested appearance and orientation.
4. Stream rendered frames and diagnostics back to XTool.
5. Refresh when the selected source changes, preserving preview state where possible.

The host protocol, authentication, transport, and rendering process are not part
of this first UI integration. They must be specified and implemented before the
canvas can execute arbitrary project SwiftUI code.

## LiveContainer investigation

LiveContainer was inspected as a possible renderer backend. Its project is an app
loader/runtime for already-compiled iOS applications, not a Swift or SwiftUI source
interpreter. Its `LiveProcess` target initializes a guest runtime and includes a
custom compiled-payload dynamic-library entry path. This can host executable code;
it cannot turn an uncompiled Swift source tree into a live SwiftUI view.

The project is licensed under AGPL-3.0. XTool does not copy or link LiveContainer
implementation code in this integration. Reusing its implementation would require
a separate licensing and architecture review.

## Preview options

A true native preview requires executable code. The practical XTool route is a
preview-only incremental compilation pipeline that builds the selected app/view
into a preview-loadable module and hosts it separately from the IPA builder. It
can skip full IPA packaging and signing, but it cannot skip compilation.

A macOS Simulator renderer is another option; it also compiles the project and
requires a reachable Mac host. A source-only SwiftUI mock renderer would support
only a limited subset of SwiftUI and would not accurately execute app state,
navigation, modifiers, or custom components, so it must not be represented as an
actual app preview.

## Isolation rules

- Keep Preview state and services separate from IPABuilderView.
- Do not change the IPA build graph or the embedded compiler engine for canvas UI.
- Do not call the IPA build action to refresh a preview.
- Label unavailable rendering honestly; never substitute a static mock and call it
  a live preview.
