# XTool Mobile background execution

## Scope

The GitHub snapshot import and IPA build actions are user-initiated long-running
operations. Both are routed through `MobileBackgroundExecution`.

## iOS 26 and later

XTool registers a wildcard task identifier under its bundle identifier and
submits a `BGContinuedProcessingTaskRequest` with the `.fail` submission
strategy. The packaged app declares the `processing` background mode and the
permitted wildcard task identifier. The operation starts from the foreground
user action and can continue when the app is backgrounded. The system displays the operation in a Live
Activity; XTool updates the task's progress and subtitle as files are imported
or build stages complete.

The expiration handler cancels the active operation. GitHub synchronization
checks task cancellation between download batches and before applying changes.
IPA builds signal cancellation through the existing build-progress object, which
the compiler pipeline checks at its stage boundaries.

## iOS 16 through iOS 25

XTool uses `UIApplication.beginBackgroundTask(withName:expirationHandler:)`
as a compatibility fallback. This only requests a finite amount of extra
execution time. It is not a guarantee that a long compile or import can finish
after the app is backgrounded.

## Recovery and limitations

- GitHub imports download into a staging directory and apply the snapshot only
  after the download and conflict checks complete. An interrupted download
  therefore does not intentionally overwrite the existing project snapshot.
- IPA builds write a build log and stage checkpoints into their build folder.
  These are retained for diagnosis if the process stops.
- Interrupted compiler work is not automatically resumed at the exact compiler
  instruction. A new build may be required.
- iOS can end a continued task under resource pressure.
- Force-quitting XTool from the app switcher cancels a continued task.
- A successful background task does not imply that the unsigned IPA is signed
  or installed.

## API verification

- `BGContinuedProcessingTask`, `BGContinuedProcessingTaskRequest`, task
  registration, submission, progress reporting, and Live Activity presentation:
  [verified: Apple Developer Documentation](https://developer.apple.com/documentation/backgroundtasks/performing-long-running-tasks-on-ios-and-ipados).
- `UIApplication.beginBackgroundTask(withName:expirationHandler:)`:
  [verified: Apple Developer Documentation](https://developer.apple.com/documentation/uikit/uiapplication/beginbackgroundtask%28withname%3Aexpirationhandler%3A%29).
- Availability and runtime behavior still require compilation against the
  packaged Xcode SDK and testing on physical iOS 26+ hardware.
