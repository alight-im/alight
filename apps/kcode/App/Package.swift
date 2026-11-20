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
  name: "KCodeApp",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "KCodeApp", targets: ["KCodeApp"])
  ],
  dependencies: [
    .package(path: "../Core")
  ],
  targets: [
    // The KCode app shell. Empty for now: a placeholder target so the
    // package exists and builds until the real app lands here.
    .target(
      name: "KCodeApp",
      dependencies: [
        .product(name: "KCodeCore", package: "core")
      ],
      swiftSettings: languageSettings
    ),
  ],
  swiftLanguageModes: [.v6]
)
