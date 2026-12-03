# SwiftUI Source Preview

The Appearance tab includes a lightweight source-level SwiftUI visualizer.
It is deliberately separate from the IPA build pipeline.

## Built-in source renderer

The renderer scans project Swift files and discovers types declared as
View with a body: some View. It parses a limited subset of common SwiftUI
containers and controls into a display tree, then renders them inside a device
frame.

It supports a device menu for iPhone portrait, iPhone landscape, and iPad, plus
System/Light/Dark appearance. The screen picker lets users inspect multiple
discovered view declarations in one project.

This is a visual approximation, not execution. It does not compile Swift code,
run app state, activate button actions, execute navigation destinations, load
the app's real assets/data, or reproduce custom modifiers and custom view
implementations. Unknown view types are shown as simplified placeholders.
The UI must describe this as a source preview, not as a live running app.

## Genuine native preview research

The compiler bundled in XTool Mobile is an ahead-of-time (AOT) compiler and
Mach-O linker. SourceKit, the Swift REPL, and JIT components are not included
in that engine. It cannot execute a SwiftUI view directly from source in-process.

Peek (https://github.com/kimikr/peek) demonstrates a more complete architecture
for native SwiftUI previews on an iPhone:

1. A paired Linux host uses the Swift compiler and Darwin SDK to compile the
   changed app sources into a preview dynamic library.
2. The host signs that library with the certificate used to sign the preview
   host app and sends it over an authenticated connection.
3. The iPhone host loads the signed library with dlopen() and hosts the
   returned SwiftUI view controller.
4. Later source changes can be rebuilt and reloaded without packaging a new IPA.

This still compiles code, but avoids building, packaging, signing, and installing
a complete IPA after every preview edit. Peek requires iOS 17+, a paired Linux
host with the Darwin Swift SDK, a matching certificate, and a dedicated host app.
Its source is MIT licensed. XTool has not integrated Peek's host, server, or
protocol in this change.

LiveContainer was also inspected. It can host already-compiled iOS applications
and compiled payloads, but is not a Swift source interpreter and does not remove
the need to compile. Its project is AGPL-3.0, so reusing its implementation would
require a separate licensing and architecture review.

## Separation rules

- Source preview must not call MobileProjectBuilder.build.
- Source preview must not link an app or package an IPA.
- The static source renderer must never be described as runtime execution.
- A future native preview host must be a separate service and protocol from IPA
  packaging, and should be tested independently on real iOS devices.
