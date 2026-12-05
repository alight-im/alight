// swift-tools-version: 6.4
import PackageDescription

/// AI subscriptions' release version. CI releases it when it names the
/// current release week (RELEASES.md).
let version: String = "26.12.1"

let swiftSettings: [SwiftSetting] = [
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .enableUpcomingFeature("InferIsolatedConformances"),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("MemberImportVisibility"),
]

/// ChatGPT subscription logins (Sign in with ChatGPT, and the Codex backend
/// and its live voice calls) on top of the AI SDK's public backends, plus the
/// provider-neutral pieces subscription logins share: the OAuth token
/// endpoint and grant, and the usage windows. Kept out of the SDK because
/// the Codex backend is not a public API.
let package = Package(
  name: "AISubscriptions",
  platforms: [.macOS(.v26), .iOS(.v16), .tvOS(.v16), .watchOS(.v9)],
  products: [.library(name: "AISubscriptions", targets: ["AISubscriptions"])],
  dependencies: [
    .package(path: "../ai-sdk/ai-core"),
    .package(path: "../ai-sdk/openai"),
    .package(path: "../model-board"),
  ],
  targets: [
    .target(
      name: "AISubscriptions",
      dependencies: [
        .product(name: "AI", package: "ai-core"),
        .product(name: "AIOpenAI", package: "openai"),
        .product(name: "ModelBoard", package: "model-board"),
      ],
      swiftSettings: swiftSettings),
    .testTarget(
      name: "AISubscriptionsTests",
      dependencies: [
        .product(name: "AI", package: "ai-core"),
        .product(name: "ModelBoard", package: "model-board"),
        "AISubscriptions",
      ],
      swiftSettings: swiftSettings),
  ],
  swiftLanguageModes: [.v6]
)
