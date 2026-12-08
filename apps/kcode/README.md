# KCode

KCode is the KiOS Xcode: a build tool that compiles SwiftPM packages
against the K frameworks (`kios/`) instead of Apple's SDK. It speaks its
own API by default and xcodebuild's API for tools that need a drop-in
Xcode replacement.

- `Core/` — `KCodeCore`, the build engine: a SwiftPM driver, the
  Apple→KiOS framework alias table, destination parsing, the `.klist`
  decoder, the toolchain/SDK stores, and the xcodebuild/xcrun/xcode-select
  argument parsers and runners. Builds with plain SwiftPM.
- `CLI/` — `kcode`, the command line over `KCodeCore`. Run under the name
  `xcodebuild`, `xcrun` or `xcode-select` and it speaks that tool's API.
- `App/` — the app shell. Empty for now.
- `shims/` — `xcodebuild`, `xcrun` and `xcode-select` shims; put the
  directory on `PATH` ahead of `/usr/bin` so tools that shell out to them
  get KCode.

The KCode guide is in `../../docs/apps/Sources/AppsDocumentation/KCodeGuide.swift`.
