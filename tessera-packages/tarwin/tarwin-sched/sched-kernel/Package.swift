// swift-tools-version: 6.2
import PackageDescription

// The scheduler as a kernel runs it (Tarwin.md sections 12 and 17.2): every
// processor's run queue, timer queue and one-shot timer, the placement
// coordinator and the deadline ledger behind the scheduler lock, over the
// boundary an architecture and the thread objects fill in, plus the
// scheduler's deadline-center publication for deep timekeeping. It is a
// package of its own because the lock is kcore's, which TarwinSched does not
// import. Its tests run it with host threads as processors, and
// `check-embedded.sh` holds it to the kernel profile for the three
// targets; the QEMU multiprocessor scheduling probes under `../tests` run it
// on four processors of each.
let package = Package(
  name: "TarwinSchedKernel",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinSchedKernel", targets: ["TarwinSchedKernel"])],
  dependencies: [
    .package(path: ".."),
    .package(path: "../../tarwin-time"),
    .package(name: "TarwinTimeDeep", path: "../../tarwin-time/deep"),
    .package(path: "../../kcore"),
    .package(name: "TarwinSchedEnergy", path: "../energy"),
  ],
  targets: [
    .target(
      name: "TarwinSchedKernel",
      dependencies: [
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinTimeDeep", package: "TarwinTimeDeep"),
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinSchedEnergy", package: "TarwinSchedEnergy"),
      ],
      swiftSettings: [
        .strictMemorySafety(), .enableExperimentalFeature("RawLayout"),
        .enableExperimentalFeature("SuppressedAssociatedTypes"),
      ]),
    .testTarget(
      name: "TarwinSchedKernelTests",
      dependencies: [
        "TarwinSchedKernel",
        .product(name: "TarwinTimeDeep", package: "TarwinTimeDeep"),
      ],
      path: "tests/TarwinSchedKernelTests"),
  ],
  swiftLanguageModes: [.v6])
