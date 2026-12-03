// swift-tools-version: 6.2
import PackageDescription

// The memory package over each architecture's own instructions: the tagged
// kernel heap of Tarwin.md section 14.3 over aarch64's memory tagging. It is
// a package of its own because it joins TarwinMM, which depends on kcore
// alone, to the architecture packages. The bindings are freestanding kernel
// code: a hosted build has only the policy choice, `check-embedded.sh`
// compiles the rest for every target, and `tests/TaggedHeapProbe/run.sh`
// runs the heap on a machine that enforces tags.
let package = Package(
  name: "TarwinMMPorts",
  platforms: [.macOS(.v15)],
  products: [.library(name: "TarwinMMPorts", targets: ["TarwinMMPorts"])],
  dependencies: [
    .package(path: ".."),
    .package(path: "../../kcore"),
    .package(path: "../../tarwin-arch-aarch64"),
  ],
  targets: [
    .target(
      name: "TarwinMMPorts",
      dependencies: [
        .product(name: "TarwinMM", package: "tarwin-mm"),
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
      ])
  ],
  swiftLanguageModes: [.v6])
