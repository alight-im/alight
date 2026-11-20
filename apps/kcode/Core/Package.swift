// swift-tools-version: 6.4
import PackageDescription

/// Swift 6.4 language settings every KCode target uses: approachable
/// concurrency, explicit `any`, and imports that must name what they use.
let languageSettings: [SwiftSetting] = [
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .enableUpcomingFeature("InferIsolatedConformances"),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
  name: "KCodeCore",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "KCodeCore", targets: ["KCodeCore"])
  ],
  dependencies: [
    // The `.klist` reader KCode shares with Harmony's App packaging.
    .package(path: "../../../swift-packages/klist")
  ],
  targets: [
    // The build engine: a SwiftPM driver, the Apple→KiOS framework alias
    // table, destination parsing and the xcodebuild-compatible request
    // parser. Everything a KCode front end (CLI now, App later) needs that
    // builds with plain SwiftPM.
    .target(
      name: "KCodeCore",
      dependencies: [.product(name: "Klist", package: "klist")],
      swiftSettings: languageSettings
    ),
    .testTarget(
      name: "KCodeCoreTests",
      dependencies: ["KCodeCore"],
      swiftSettings: languageSettings
    ),
  ],
  swiftLanguageModes: [.v6]
)
