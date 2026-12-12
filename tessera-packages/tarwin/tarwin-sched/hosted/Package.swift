// swift-tools-version: 6.2
import PackageDescription

// The scheduler on the hosted machine (Tarwin.md sections 12.6 and 12.7):
// the hosted port's machine boundary as the scheduler's `SchedulerMachine`,
// the machine's performance-request registers as its coordinated frequency
// hardware, and the machine's operating points and idle states as the
// scheduler's tables, and the power package's thermal governor as the
// frequency pass's ceiling (section 26.4 rule 1).
let package = Package(
  name: "TarwinSchedHosted",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinSchedHosted", targets: ["TarwinSchedHosted"])],
  dependencies: [
    .package(path: ".."),
    .package(path: "../sched-kernel"),
    .package(path: "../energy"),
    .package(path: "../../tarwin-time"),
    .package(name: "TarwinTimeDeep", path: "../../tarwin-time/deep"),
    .package(path: "../../tarwin-arch-hosted"),
    .package(path: "../../tarwin-power"),
    .package(name: "TarwinThermal", path: "../../tarwin-power/thermal"),
    .package(name: "TarwinPowerKernel", path: "../../tarwin-power/power-kernel"),
    .package(path: "../../kcore"),
  ],
  targets: [
    .target(
      name: "TarwinSchedHosted",
      dependencies: [
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinSchedKernel", package: "sched-kernel"),
        .product(name: "TarwinSchedEnergy", package: "energy"),
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinTimeDeep", package: "TarwinTimeDeep"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinPowerHosted", package: "tarwin-power"),
        .product(name: "TarwinThermal", package: "TarwinThermal"),
        .product(name: "TarwinPowerKernel", package: "TarwinPowerKernel"),
        .product(name: "KCore", package: "kcore"),
      ]),
    .testTarget(
      name: "TarwinSchedHostedTests",
      dependencies: [
        "TarwinSchedHosted", .product(name: "TarwinSchedEnergy", package: "energy"),
        .product(name: "TarwinThermal", package: "TarwinThermal"),
      ]),
  ],
  swiftLanguageModes: [.v6])
