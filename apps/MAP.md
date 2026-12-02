# apps

The apps the public mirror publishes.

| Folder | What it is |
| --- | --- |
| `kcode/` | KCode, the KiOS Xcode: `Core/` (the SwiftPM build engine, Apple→KiOS framework aliasing, xcodebuild argument compatibility), `CLI/` (`kcode`, plus an `xcodebuild` shim in `shims/` so tools can use it as a drop-in Xcode replacement), `App/` (the app shell, empty for now) |
| `kira-live/` | Kira Live: a shell you push an app to with `kira push <address>` while you write it |
