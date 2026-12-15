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
  name: "KCodeCLI",
  platforms: [.macOS(.v26)],
  products: [
    .executable(name: "kcode", targets: ["kcode"])
  ],
  dependencies: [
    .package(path: "../Core"),
    .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
  ],
  targets: [
    // `kcode`, the command line over KCodeCore: the new API by default and
    // the xcodebuild-compatible one behind `--xcodebuild`, the
    // `xcodebuild` subcommand or an `xcodebuild` argv[0].
    .executableTarget(
      name: "kcode",
      dependencies: [
        .product(name: "KCodeCore", package: "core"),
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ],
      swiftSettings: languageSettings
    ),
    .testTarget(
      name: "KCodeCLITests",
      dependencies: [
        "kcode",
        .product(name: "KCodeCore", package: "core"),
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ],
      swiftSettings: languageSettings
    ),
  ],
  swiftLanguageModes: [.v6]
)
