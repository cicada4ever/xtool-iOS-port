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

## Isolation rules

- Keep Preview state and services separate from IPABuilderView.
- Do not change the IPA build graph or the embedded compiler engine for canvas UI.
- Do not call the IPA build action to refresh a preview.
- Label unavailable rendering honestly; never substitute a static mock and call it
  a live preview.
