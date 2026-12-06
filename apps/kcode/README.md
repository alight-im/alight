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

## The kcode API (default)

```sh
kcode build                          # swift build, with KiOS aliases
kcode build --scheme App -c Release  # resolve a scheme through the manifest
kcode build --destination 'platform=iOS Simulator,name=iPhone 17'
kcode build --destination 'platform=macOS,variant=Mac Catalyst'
kcode run [-- args…]                 # build and run the executable
kcode test [--filter Regex] [--skip Regex] [--coverage] [--result-bundle path]
kcode list [--json]                  # the package's products and targets
kcode clean
kcode build --dry-run                # print the swift command, don't run it
kcode new <name> [--type app]        # package init; app type ships Info.klist
kcode bundle                         # build + assemble <product>.app (Contents/MacOS + Info.klist/Info.plist)
kcode deps|resolve|update            # swift package dependency passthroughs
kcode doctor                         # report toolchain/SDK/kios/PATH resolution
```

Build products do not go into the package's `.build`. Every package path
gets a stable `<package-folder>-<path fingerprint>` directory under
`$KCODE_DERIVED_DATA`, `$KCODE_HOME/DerivedData` or
`~/.kcode/DerivedData`; build, test, run, dependency resolution and clean
all use that same scratch directory. `--derived-data` (or xcodebuild's
`-derivedDataPath`) chooses the scratch directory explicitly. Build, test
and run pass SwiftPM's `--disable-automatic-resolution`: they never rewrite
`Package.resolved` inside the checkout; `kcode resolve` or `kcode update`
is the explicit dependency-resolution step. `--jobs <count>` caps SwiftPM's
concurrent build work for build, test, run and `kcode kios build` (the
xcodebuild-compatible `-jobs` does the same).

For a package inside a KiOS tree, `kcode run` also starts the program with
`PACKAGE_RESOURCE_BUNDLE_PATH` naming the products directory and, on targets
with a host-bridge implementation, builds `Tools/KiosHostBridge` for the
same triple when no compatible library is already present. It starts the
program with `KIOS_HOST_BRIDGE` naming that library. Explicit environment
variables with those names always win.

An iOS Simulator test uses the destination runtime rather than the macOS
host. KCode first cross-compiles the package with SwiftPM's
`swift build --build-tests`, then chooses the destination's available iOS
simulator (preferring one already booted), boots it with CoreSimulator, and
spawns the test harnesses there. XCTest bundles run through the simulator
runtime's `xctest`; Swift Testing bundles run through a small
destination-built launcher which dlopens the `.xctest` binary and enters the
testing library's SwiftPM entry point after the image is loaded. Unlike a
macOS test bundle, an iOS `.xctest` bundle is a loadable bundle with no
generated executable `main` for a host-style helper to call.
`--filter` and `--skip` are forwarded to Swift Testing, which applies them at
runtime. XCTest test enumeration is not yet available inside the simulator,
so a filtered simulator run skips the XCTest harness rather than running the
wrong tests; an unfiltered run executes it. Simulator coverage collection is
not yet supported and is rejected explicitly. `kcode test --dry-run` for this
destination prints the cross-compile command and states that simulator boot
and harness spawning follow; it is never treated as a build.

`swift run` itself needs an executable target, while a package can keep an
app entry point in a library target for a bundling tool. `kcode run`
therefore resolves the selection through the manifest before invoking
SwiftPM: an executable selection is used unchanged, the package's one
executable is the default, and a library target or product selects the
executable whose sibling-target dependency graph reaches the target nearest
to that entry point. This maps an iOS-style app-entry target onto the
app's runnable executable instead of a helper executable that merely shares
a deep support target. Ambiguous packages ask for `--scheme`, `--product`
or `--target`.

A Mac Catalyst run also needs the platform's application-bundle shape:
UIKit serves scenes only to a process started from a `.app`. After the
selection is resolved, KCode builds the executable with SwiftPM, copies it
into `<derived-data>/Applications/<name>.app/Contents/MacOS/<name>` with
the scene application metadata, and starts that bundled executable instead
of the bare products-directory executable. `kcode run --dry-run` prints the
SwiftPM build command, the staging location as a comment and the exact
bundled executable invocation, including its path.

## Project config — kcode.klist

A `kcode.klist` beside `Package.swift` sets project defaults a command
line can still override: `Toolchain`, `SDK`, `Scheme`, `Configuration`,
`KiOSTree`, `Aliases` (extra Apple→K pairs), `SwiftFlags`/`CFlags`/`LDFlags`,
`Kios` (`<false/>` disables aliasing) and `ResultBundle`.

## The KiOS tree

`kcode kios` locates the `kios/` framework tree — `KCODE_KIOS`, the
config's `KiOSTree`, or a `kios/` beside the package or any ancestor —
and `kcode kios build --out <path>` builds every `K*` package and
collects its `.swiftmodule`s into `<sdk>/usr/lib/kios` (writing an
`SDKSettings.klist` when the SDK has none), including generated re-export
modules for Apple's underscore-prefixed SwiftUI integration surface when a
framework package does not already ship one. `--only <package>` repeated
narrows the umbrella to the named framework packages; their local KiOS
dependency closures still compile and join the module inventory, without
becoming redundant direct edges in the generated package graph. C targets' public header
trees and module maps go into the module set's `ClangModules` directory,
including every vendored `ThirdParty` package's interface trees and the
maps SwiftPM generates for C targets without a checked-in map; generated
maps are rewritten relative to their copied headers so the SDK stays
relocatable. A later compile can therefore resolve the Clang modules the
Swift modules import. A `--destination` cross build writes its module set
to a child named by its target triple, so one SDK can carry every platform's modules
at once. The output is an SDK `--sdk`/`-sdk` compiles against
immediately, modules and aliases included.

When the graph carries KFoundation, `kcode kios build` first builds the
umbrella's small `KiosFoundationBootstrap` target. Framework packages
import `Foundation` without declaring that replacement in their manifests,
so this first pass makes the vendored `Foundation.swiftmodule` available
before any framework sibling can bind the import to the platform SDK.

Framework targets always compile with `-enable-library-evolution`: the
module set is an ABI-carrying Apple-framework replacement, so this is part
of the build rather than an option. The build also assembles
`libKiosOpenSourceFoundation.a` and `libKiosFrameworkSet.a` from the
objects it just produced, including Core Foundation's Apple key aliases
when the target uses Mach-O.

```sh
kcode kios path                      # where the tree resolves from here
kcode kios list                      # its framework packages
kcode kios build --out KiOS.sdk      # build it into an SDK
kcode kios build --out KiOS.sdk --destination 'platform=macOS,variant=Mac Catalyst'
                                     # add the Catalyst module set
kcode kios build --out KiOS.sdk --only KwiftUI --only KFoundation
                                     # bring up one framework closure at a time
```

## Toolchains

Like Xcode, KCode owns its Swift installations. Every toolchain is an
`.xctoolchain`-style bundle (`<name>.xctoolchain/usr/bin/swift`); each
KCode release bundles one under `Toolchains/` next to the binary, and any
number more live side by side in the toolchains directory
(`~/.kcode/toolchains`, or `$KCODE_HOME/toolchains`, or
`$KCODE_TOOLCHAINS`).

```sh
kcode toolchain list [--json]        # bundled + installed toolchains
kcode toolchain install <path>       # copy a toolchain into the directory
kcode toolchain use <id>             # the default (xcode-select -s)
kcode toolchain path [id]            # where one lives / what a build uses
kcode build --toolchain <id-or-path> # build with a specific one
```

A build resolves its `swift` in this order: `--toolchain`
(`-toolchain` in compat mode) → `KCODE_TOOLCHAIN` → `KCODE_SWIFT` → the
selected toolchain → the bundled toolchain → `swift` on `PATH`.

## SDKs

An SDK is a `<name>.sdk` directory with an `SDKSettings.klist`
(`SDKSettings.plist` works too, for Xcode-format SDKs) and a sysroot
layout underneath — `usr/lib/kios` holds the K modules it ships. SDKs
live in three places: inside a toolchain at `usr/lib/kios/SDKs`, in
KCode's bundled `SDKs` directory, and in the SDKs directory
(`~/.kcode/SDKs`, or `$KCODE_HOME/SDKs`, or `$KCODE_SDKS`).

```sh
kcode sdk list [--json]              # every SDK a build can use
kcode sdk install <path>             # copy an SDK into the directory
kcode sdk path <id>                  # where one lives
kcode build --sdk <name-or-path>     # compile against it
```

A build picks its SDK from `--sdk` (`-sdk` in compat mode) or
`KCODE_SDK`: a canonical name matched against the resolved toolchain's
SDKs first, then installed, then bundled; or a path to a `.sdk`
directory. When neither is set and KiOS aliasing is on, the visible KiOS
module overlay named `kios` applies automatically — that is the SDK
`kcode kios build` writes by default, so building the tree once is enough
for later bare `kcode build` and `kcode run` invocations. `--no-kios`
leaves that implicit overlay out; an explicit SDK always wins. For a host
build the SDK's `usr/lib/kios` joins the K-module search paths; for a
cross build only that target triple's child, such as
`usr/lib/kios/arm64-apple-ios27.0-macabi`, can join them. Host modules are
never substituted for a missing destination set: Swift modules record the
target they were compiled for. KCode reads SDK settings — and toolchain
`Info.klist` files — with its own `.klist` decoder.

The module directory carries more than Swift interfaces: host
compiler-plugin tools copied as `<module>-tool` are passed to `swiftc`
with `-load-plugin-executable`, an open-source `Foundation` module makes
the compile define `KIOS_OPEN_SOURCE_FOUNDATION` and implicitly import
`FoundationNetworking`, `FoundationXML` and (for Apple targets) `Darwin`,
and the aggregate `libKiosFrameworkSet.a` /
`libKiosOpenSourceFoundation.a` archives join executable links when they
are present.

A build carrying a KiOS module set mediates compiler invocations through
KCode itself (`SWIFT_EXEC`). In a destination build the compiler proxy raises
same-platform versioned triples to the destination triple, strips the target
module directories, their search paths and archives, the framework aliases,
`KIOS_OPEN_SOURCE_FOUNDATION` and the target `FoundationNetworking`/
`FoundationXML` imports from host macro/build-plugin compiles, and invokes
the selected toolchain's real `swiftc`. The forced `Darwin` import stays for
host compiles on Apple hosts and is stripped on Linux, Windows, Android and
web hosts, whose toolchains have no Darwin module. That compiler is resolved
through the selected `swift`'s own target information, so a launcher or
queued `swift` cannot accidentally pair the build with an older `swiftc`
elsewhere on `PATH`. The proxy also applies the small amount of
module-specific dependency behavior Harmony's graph needs without rewriting
dependency checkouts:
`Atomics` does not receive the forced Foundation compatibility imports,
`HarmonyApp` can still name the K geometry modules it imports directly,
`Crypto` never aliases `CryptoKit` to itself, and Clerk targets receive the
`CryptoKit=Crypto` fallback only when no other `CryptoKit` alias is active.
A host module-set build uses the same proxy for those per-module rules; with
no second destination there is nothing to strip.

Apple framework imports are aliased to KiOS by default
(`-module-alias SwiftUI=KwiftUI`, `UIKit=KUIKit`, …). A build whose graph
carries one of those framework modules always passes
`-enable-library-evolution`, whether the framework comes from the generated
framework-set SDK or is compiled as a package dependency of the app. Apple's
underscore-prefixed SwiftUI integration modules are real modules rather than
aliases: `kcode kios build` adds any missing `_AuthenticationServices_SwiftUI`
or `_PhotosUI_SwiftUI` re-export target to the framework-set umbrella, since
the compiler rejects two aliases sharing one underlying K module. An alias
is emitted only when its K module is resolvable: declared in the package's
dependency graph, found under `--kios-modules <dir>` (added to the
compiler's and linker's search path), or shipped inside the resolved
SDK or toolchain at `usr/lib/kios` — the directory KiOS carries its
modules in, mirroring `usr/lib/swift`. `--no-kios` or
`KCODE_NO_KIOS=1` builds against the real SDK. `KCODE_SWIFT` overrides
the `swift` executable.

## The xcodebuild API (older, behind a flag)

For tools that call `xcodebuild`:

```sh
kcode --xcodebuild -project App.xcodeproj -scheme App build
kcode xcodebuild test -scheme App -destination 'platform=macOS'
PATH="…/kcode/shims:$PATH" xcodebuild -list
```

Supported: `build`, `test`, `clean`, `-list`, `-showBuildSettings`
(`-json` for machine output), `-version`,
`-project`/`-workspace` (resolves to the containing package),
`-package`, `-scheme`, `-target`, `-configuration`, `-destination`,
`-sdk`, `-toolchain`, `-derivedDataPath`, `-only-testing:`,
`-skip-testing:`, `-enableCodeCoverage`, `-resultBundlePath` (writes an
xcresult-shaped bundle with `Info.plist` + `test-results.json`),
`-resolvePackageDependencies` and `SETTING=value` pairs
(recorded, passed through to `-showBuildSettings`; `ENABLE_KIOS_ALIASING=NO`
disables the aliases). `archive`, `analyze` and friends report a clear
unsupported-option error.

## xcrun and xcode-select

Running under those names (a shim or a renamed binary) makes KCode speak
their APIs too — this is how tools that probe the toolchain before
building get KCode unmodified:

```sh
xcrun --find swift                   # resolves through the toolchain store
xcrun swift build                    # runs it with the resolved toolchain
xcrun --toolchain pinned clang -v    # -n/--dry-run, --sdk and --toolchain work
xcode-select -p                      # the selected toolchain's path
xcode-select -s <id-or-path>         # select one (kcode toolchain use)
```
