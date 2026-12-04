// swift-tools-version: 6.4
import CompilerPluginSupport
import PackageDescription

/// KwiftLog's release version. CI releases it when it names the current
/// release week (RELEASES.md).
let version: String = "26.12.1"

/// Compile-time-aware structured logging for Swift, with lazy capture,
/// per-subsystem runtime filtering and pluggable backends.
let package = Package(
  name: "KwiftLog",
  platforms: [.macOS(.v26), .iOS(.v16), .tvOS(.v16), .watchOS(.v9)],
  products: [
    .library(name: "KwiftLog", targets: ["KwiftLog"]),
    // swift-log `Logger` calls routed into KwiftLog's backends.
    .library(name: "KwiftLogSwiftLog", targets: ["KwiftLogSwiftLog"]),
    // Entries sent in batches to an HTTP log service (ACS `v1/logs`).
    .library(name: "KwiftLogShipping", targets: ["KwiftLogShipping"]),
  ],
  dependencies: [
    .package(url: "https://github.com/swiftlang/swift-syntax", exact: "604.0.0"),
    .package(url: "https://github.com/apple/swift-log.git", from: "1.17.0"),
  ],
  targets: [
    .macro(
      name: "KwiftLogMacros",
      dependencies: [
        .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
        .product(name: "SwiftSyntax", package: "swift-syntax"),
        .product(name: "SwiftSyntaxBuilder", package: "swift-syntax"),
        .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
      ]
    ),
    .target(name: "KwiftLog", dependencies: ["KwiftLogMacros"]),
    .target(
      name: "KwiftLogSwiftLog",
      dependencies: ["KwiftLog", .product(name: "Logging", package: "swift-log")]
    ),
    .target(name: "KwiftLogShipping", dependencies: ["KwiftLog"]),
    .testTarget(name: "KwiftLogTests", dependencies: ["KwiftLog", "KwiftLogShipping", "KwiftLogSwiftLog"]),
  ],
  swiftLanguageModes: [.v6]
)
