// swift-tools-version: 6.2
import PackageDescription

// Deep timekeeping (Tarwin.md section 17): the layer-1 composition pieces a
// native kernel puts between its architectural counter/timer ports and the
// subsystems that publish deadlines. The package owns boot clocksource
// calibration hand-off, cross-subsystem deadline coalescing, time-page
// publication and per-CPU tickless comparator programming. It has no
// scheduler, object or system-call dependency: those layers publish their
// already-coalesced earliest windows here.
let package = Package(
  name: "TarwinTimeDeep",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinTimeDeep", targets: ["TarwinTimeDeep"])],
  dependencies: [.package(path: "..")],
  targets: [
    .target(
      name: "TarwinTimeDeep",
      dependencies: [.product(name: "TarwinTime", package: "tarwin-time")],
      swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinTimeDeepTests",
      dependencies: ["TarwinTimeDeep"],
      path: "Tests/TarwinTimeDeepTests"),
  ],
  swiftLanguageModes: [.v6])
