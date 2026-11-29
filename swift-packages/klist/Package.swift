// swift-tools-version: 6.0
import PackageDescription

/// Klist: reads `.klist` files, our typed settings format
/// (languages/klf-kira/languages/kira/docs/klist.md), as property-list-shaped
/// values or as `Decodable` types. Foundation only: FoundationXML on Linux.
let package = Package(
  name: "Klist",
  platforms: [.iOS(.v16), .macOS(.v13)],
  products: [.library(name: "Klist", targets: ["Klist"])],
  targets: [
    .target(name: "Klist"),
    .testTarget(name: "KlistTests", dependencies: ["Klist"]),
  ],
  swiftLanguageModes: [.v6]
)
