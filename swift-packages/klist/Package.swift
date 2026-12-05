// swift-tools-version: 6.4
import PackageDescription

/// Klist's release version. CI releases it when it names the current
/// release week (RELEASES.md).
let version: String = "26.12.1"

/// Klist: reads and writes `.klist` files, our typed settings format
/// (languages/klf-kira/languages/kira/docs/klist.md), as property-list-shaped
/// values or as `Codable` types. Foundation only: FoundationXML on Linux.
let package = Package(
  name: "Klist",
  platforms: [.iOS(.v16), .macOS(.v26)],
  products: [.library(name: "Klist", targets: ["Klist"])],
  targets: [
    .target(name: "Klist"),
    .testTarget(name: "KlistTests", dependencies: ["Klist"]),
  ],
  swiftLanguageModes: [.v6]
)
