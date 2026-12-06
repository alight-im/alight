// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinPanic",
  platforms: [.macOS("26.0")],
  products: [
    .library(name: "TarwinPanic", targets: ["TarwinPanic"]),
    // The linked kernel's panic entries. It needs the composition's
    // `tarwin_panic_platform_*` symbols to link.
    .library(name: "TarwinPanicEntry", targets: ["TarwinPanicEntry"]),
    // The linked kernel's watchdog and lockup entries. It needs the
    // composition's `tarwin_watchdog_platform_*` symbols to link.
    .library(name: "TarwinWatchdogEntry", targets: ["TarwinWatchdogEntry"]),
    // The linked kernel's system-critical service entries. It needs the
    // composition's `tarwin_critical_platform_*` symbols to link.
    .library(name: "TarwinCriticalEntry", targets: ["TarwinCriticalEntry"]),
  ],
  dependencies: [.package(path: "../kcore")],
  targets: [
    .target(name: "TarwinPanic", dependencies: [.product(name: "KCore", package: "kcore")]),
    .target(
      name: "TarwinPanicEntry",
      dependencies: ["TarwinPanic", .product(name: "KCore", package: "kcore")],
      swiftSettings: [.enableExperimentalFeature("Extern")]),
    .target(
      name: "TarwinWatchdogEntry",
      dependencies: ["TarwinPanic", "TarwinPanicEntry", .product(name: "KCore", package: "kcore")],
      swiftSettings: [.enableExperimentalFeature("Extern")]),
    .target(
      name: "TarwinCriticalEntry",
      dependencies: ["TarwinPanic", "TarwinPanicEntry", .product(name: "KCore", package: "kcore")],
      swiftSettings: [.enableExperimentalFeature("Extern")]),
    // SwiftPM links every test target in this package into one test bundle,
    // so the composition's panic platform symbols must have exactly one home.
    // This support target is that home; entry tests share its machine rather
    // than each defining another copy of the same C symbols.
    .target(
      name: "TarwinEntryTestPlatform",
      dependencies: ["TarwinPanicEntry", "TarwinPanic", .product(name: "KCore", package: "kcore")],
      path: "tests/TarwinEntryTestPlatform",
      swiftSettings: [.enableExperimentalFeature("Extern")]),
    .testTarget(
      name: "TarwinPanicTests",
      dependencies: ["TarwinPanic", .product(name: "KCore", package: "kcore")],
      path: "tests/TarwinPanicTests"),
    .testTarget(
      name: "TarwinPanicEntryTests",
      dependencies: [
        "TarwinEntryTestPlatform", "TarwinPanicEntry", "TarwinPanic",
        .product(name: "KCore", package: "kcore"),
      ],
      path: "tests/TarwinPanicEntryTests",
      swiftSettings: [.enableExperimentalFeature("Extern")]),
    .testTarget(
      name: "TarwinWatchdogEntryTests",
      dependencies: [
        "TarwinEntryTestPlatform", "TarwinWatchdogEntry", "TarwinPanicEntry", "TarwinPanic",
        .product(name: "KCore", package: "kcore"),
      ],
      path: "tests/TarwinWatchdogEntryTests",
      swiftSettings: [.enableExperimentalFeature("Extern")]),
    .testTarget(
      name: "TarwinCriticalEntryTests",
      dependencies: [
        "TarwinCriticalEntry", "TarwinEntryTestPlatform", "TarwinPanicEntry", "TarwinPanic",
        .product(name: "KCore", package: "kcore"),
      ],
      path: "tests/TarwinCriticalEntryTests",
      swiftSettings: [.enableExperimentalFeature("Extern")]),
  ]
)
