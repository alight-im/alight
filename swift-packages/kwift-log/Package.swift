// swift-tools-version: 6.4
import CompilerPluginSupport
import PackageDescription

/// KwiftLog's release version. CI releases it when it names the current
/// release week (RELEASES.md).
let version: String = "26.12.1"

/// Compile-time-aware structured logging for Swift, with lazy capture,
/// per-subsystem runtime filtering, Kten records, a crash-safe local spool
/// and a separate shipper (docs: Logging).
let package = Package(
  name: "KwiftLog",
  platforms: [.macOS(.v26), .iOS(.v16), .tvOS(.v16), .watchOS(.v9)],
  products: [
    .library(name: "KwiftLog", targets: ["KwiftLog"]),
    // swift-log `Logger` calls routed into KwiftLog's backends.
    .library(name: "KwiftLogSwiftLog", targets: ["KwiftLogSwiftLog"]),
    // The spool shipper: spools, crash reports and the journal to the log service.
    .library(name: "KwiftLogShipping", targets: ["KwiftLogShipping"]),
    // The machine's shipper: every spool under a root to the log service.
    .executable(name: "kwift-log-shipper", targets: ["kwift-log-shipper"]),
  ],
  dependencies: [
    .package(url: "https://github.com/swiftlang/swift-syntax", exact: "604.0.0"),
    .package(url: "https://github.com/apple/swift-log.git", from: "1.17.0"),
    .package(path: "../kten"),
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
    // The crash handler, in C: it runs inside a signal handler.
    .target(name: "CKwiftLogCrash"),
    .target(name: "KwiftLog", dependencies: ["KwiftLogMacros", "CKwiftLogCrash", .product(name: "Kten", package: "kten")]),
    .target(
      name: "KwiftLogSwiftLog",
      dependencies: ["KwiftLog", .product(name: "Logging", package: "swift-log")]
    ),
    .target(name: "KwiftLogShipping", dependencies: ["KwiftLog", .product(name: "Kten", package: "kten")]),
    .executableTarget(name: "kwift-log-shipper", dependencies: ["KwiftLog", "KwiftLogShipping"]),
    // What logging costs (docs: Logging, Performance).
    .executableTarget(name: "kwift-log-benchmark", dependencies: ["KwiftLog", .product(name: "Kten", package: "kten")]),
    // A process that logs and then traps, for the crash capture tests.
    .executableTarget(name: "kwift-log-crash-writer", dependencies: ["KwiftLog"]),
    .testTarget(
      name: "KwiftLogTests",
      dependencies: [
        "KwiftLog", "KwiftLogShipping", "KwiftLogSwiftLog", "kwift-log-crash-writer", .product(name: "Kten", package: "kten"),
      ]
    ),
  ],
  swiftLanguageModes: [.v6]
)
