// swift-tools-version: 6.4
import PackageDescription

let package = Package(
  name: "CairnExternal",
  platforms: [.macOS(.v26), .iOS(.v26), .tvOS(.v26), .watchOS(.v26), .visionOS(.v26)],
  products: [
    .library(name: "CairnAPIExternalFramework", targets: ["CairnAPIExternalFramework"]),
    .library(name: "CairnExternalFramework", targets: ["CairnExternalFramework"]),
    .library(name: "CairnCommandExternalFramework", targets: ["CairnCommandExternalFramework"]),
    .library(name: "CairnClient", targets: ["CairnClient"]),
    .library(name: "CairnMerge", targets: ["CairnMerge"]),
    .library(name: "CairnCompression", targets: ["CairnCompression"]),
    .library(name: "CairnExternalUI", targets: ["CairnExternalUI"]),
    // The iPhone and iPad app's models (paged lists, sign-in, review) and
    // its plain SwiftUI screens; the private app draws the same screens
    // inside its own design system.
    .library(name: "CairnMobileExternalFramework", targets: ["CairnMobileExternalFramework"]),
    .library(name: "CairnMobileExternalUI", targets: ["CairnMobileExternalUI"]),
    // Not "Cairn": beside the "cairn" command line, the two products share
    // one intermediates folder on a case-insensitive volume and corrupt
    // each other's build.
    .executable(name: "CairnDesktop", targets: ["CairnUIExternalApp"]),
    .executable(name: "cairn", targets: ["CairnExternalApp"]),
    .executable(name: "cairnd", targets: ["CairnDaemonExternalApp"]),
    .executable(name: "cairn-bench", targets: ["cairn-bench"]),
    .executable(name: "CairnMobile", targets: ["CairnMobileExternalApp"]),
  ],
  dependencies: [
    .package(path: "../../swift-packages/kten"),
    .package(path: "../../swift-packages/kwift-log"),
    .package(path: "ThirdParty/blake3-swift"),
  ],
  targets: [
    .target(name: "CairnMerge"),
    .target(name: "CLZFSE", exclude: ["LICENSE", "UPSTREAM.md"]),
    .target(
      name: "CairnCompression",
      dependencies: ["CLZFSE"]
    ),
    .target(
      name: "CairnAPIExternalFramework",
      dependencies: [
        "CairnCompression",
        .product(name: "BLAKE3", package: "blake3-swift"),
      ]
    ),
    .target(
      name: "CairnExternalFramework",
      dependencies: [
        "CairnAPIExternalFramework",
        "CairnMerge",
        "CairnCompression",
        .product(name: "Kten", package: "kten"),
        .product(name: "BLAKE3", package: "blake3-swift"),
        .target(name: "CairnFuse", condition: .when(platforms: [.linux])),
        .target(name: "CairnCloudFiles", condition: .when(platforms: [.windows])),
      ]
    ),
    .target(
      name: "CairnClient",
      dependencies: ["CairnExternalFramework", "CairnAPIExternalFramework"]
    ),
    .target(name: "CairnFuse", linkerSettings: [.linkedLibrary("fuse3")]),
    .target(name: "CairnCloudFiles", cxxSettings: [.headerSearchPath("include")]),
    .target(name: "CairnExternalUI", dependencies: ["CairnAPIExternalFramework"]),
    .executableTarget(name: "CairnUIExternalApp", dependencies: ["CairnExternalUI"]),
    .target(
      name: "CairnMobileExternalFramework",
      dependencies: ["CairnAPIExternalFramework", .product(name: "KwiftLog", package: "kwift-log")]
    ),
    .target(name: "CairnMobileExternalUI", dependencies: ["CairnMobileExternalFramework"]),
    .executableTarget(
      name: "CairnMobileExternalApp",
      dependencies: ["CairnMobileExternalFramework", "CairnMobileExternalUI"]
    ),
    .target(name: "CairnCommandExternalFramework", dependencies: ["CairnExternalFramework"]),
    .executableTarget(name: "CairnExternalApp", dependencies: ["CairnCommandExternalFramework"]),
    .executableTarget(name: "CairnDaemonExternalApp", dependencies: ["CairnExternalFramework"]),
    .executableTarget(
      name: "cairn-bench",
      dependencies: ["CairnExternalFramework", "CairnAPIExternalFramework"]
    ),
    .testTarget(name: "CairnMergeTests", dependencies: ["CairnMerge"]),
    .testTarget(
      name: "CairnClientTests",
      dependencies: ["CairnExternalFramework", "CairnAPIExternalFramework", "CairnClient", "CairnCompression"]
    ),
    .testTarget(
      name: "CairnMobileExternalFrameworkTests",
      dependencies: ["CairnMobileExternalFramework", "CairnAPIExternalFramework"]
    ),
    .testTarget(name: "CairnCompressionTests", dependencies: ["CairnCompression", "CLZFSE"]),
  ]
)
