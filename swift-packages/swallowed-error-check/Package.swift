// swift-tools-version: 6.4
import PackageDescription

/// SwallowedErrorCheck's release version. CI releases it when it names the current
/// release week (RELEASES.md).
let version: String = "26.12.1"

/// A build plugin that fails a build on a swallowed or forced error: every
/// `try?`, every `try!` and every empty `catch`. The AI SDK and ModelBoard apply it to all their
/// targets. It stands alone so open-source packages need nothing from an app.
let package = Package(
  name: "swallowed-error-check",
  platforms: [.macOS(.v26)],
  products: [
    .plugin(name: "SwallowedErrorCheck", targets: ["SwallowedErrorCheck"])
  ],
  dependencies: [
    .package(url: "https://github.com/swiftlang/swift-syntax", from: "604.0.0")
  ],
  targets: [
    // Parses each source file and reports every swallowed error.
    .executableTarget(
      name: "swallowed-error-check-tool",
      dependencies: [
        .product(name: "SwiftSyntax", package: "swift-syntax"),
        .product(name: "SwiftParser", package: "swift-syntax"),
      ]
    ),
    // Runs the checker over each target's sources before it compiles.
    .plugin(
      name: "SwallowedErrorCheck",
      capability: .buildTool(),
      dependencies: ["swallowed-error-check-tool"]
    ),
  ],
  swiftLanguageModes: [.v6]
)
