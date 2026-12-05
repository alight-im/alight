// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinUpdate",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinUpdate", targets: ["TarwinUpdate"]),
    .library(name: "TarwinUpdateAuthority", targets: ["TarwinUpdateAuthority"]),
    .library(name: "TarwinUpdateHosted", targets: ["TarwinUpdateHosted"]),
    .library(name: "TarwinUpdateDevices", targets: ["TarwinUpdateDevices"]),
    .library(name: "TarwinUpdateDrivers", targets: ["TarwinUpdateDrivers"]),
    .library(name: "TarwinUpdateProcesses", targets: ["TarwinUpdateProcesses"]),
    .library(name: "TarwinUpdateLive", targets: ["TarwinUpdateLive"]),
    .library(name: "TarwinUpdateNet", targets: ["TarwinUpdateNet"]),
    .library(name: "TarwinUpdateFiles", targets: ["TarwinUpdateFiles"]),
    .library(name: "TarwinTrainPublish", targets: ["TarwinTrainPublish"]),
  ],
  dependencies: [
    .package(path: "../kcore"), .package(path: "../tarwin-boot"), .package(path: "../trfs"),
    .package(path: "../tarboot"), .package(path: "../tarwin-security"),
    .package(path: "../tarwin-arch-hosted"), .package(path: "../tarwin-device"),
    .package(path: "../tarwin-power"), .package(path: "../tarwin-task"),
    // The update service's network transport (hosted in user space).
    .package(path: "../libtessera"),
    .package(name: "LibTesseraTarwin", path: "../../libtessera/app/Backend/Tarwin"),
    .package(path: "../tarwin-syscall"),
    // Hosted, for the tests and the benchmark: the linker of a kernel image.
    .package(path: "../tarwin-image"),
  ],
  targets: [
    // SHA-256 and the system-call table digest, apart so that the build step
    // below can use them.
    .target(name: "TarwinUpdateDigest"),
    // §33: the train version, its windows and the change log, apart for the
    // same reason.
    .target(
      name: "TarwinUpdateVersion",
      dependencies: ["TarwinUpdateDigest", .product(name: "TarwinBoot", package: "tarwin-boot")]),
    .target(
      name: "TarwinUpdate",
      dependencies: [
        "TarwinUpdateDigest", "TarwinUpdateVersion",
        .product(name: "TarwinBoot", package: "tarwin-boot"),
      ],
      plugins: ["CallTableDigest", "RunningTrain"]),
    // Generates `runningTrainWindow` from `TARWIN-CHANGES.md` in every build
    // of `TarwinUpdate`.
    .plugin(
      name: "RunningTrain", capability: .buildTool(), dependencies: ["tarwin-train-window"]),
    .executableTarget(
      name: "tarwin-train-window",
      dependencies: ["TarwinUpdateVersion", .product(name: "TarwinBoot", package: "tarwin-boot")]),
    // Generates `runningSystemCallTable` from the system-call package's table
    // in every build of `TarwinUpdate`.
    .plugin(
      name: "CallTableDigest", capability: .buildTool(),
      dependencies: ["tarwin-call-table-digest"]),
    // The platform's `TrainAuthority`: `tarboot`'s own verification.
    .target(
      name: "TarwinUpdateAuthority",
      dependencies: [
        "TarwinUpdate", .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "KCore", package: "kcore"), .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
      ]),
    // §29.3 step 3: DeviceKit's quiesce of every device, over the device
    // registry and the restart transition of the power plane.
    .target(
      name: "TarwinUpdateDevices",
      dependencies: [
        "TarwinUpdate", .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinPowerDevices", package: "tarwin-power"),
      ]),
    // §33.3: the DeviceKit manager's report of required drivers as the
    // inventory a train is verified against. For the update service.
    .target(
      name: "TarwinUpdateDrivers",
      dependencies: [
        "TarwinUpdate", .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
      ]),
    // §29.3 step 3: the kernel's stop of every process, over the job tree.
    .target(
      name: "TarwinUpdateProcesses",
      dependencies: ["TarwinUpdate", .product(name: "TarwinTaskCore", package: "tarwin-task")]),
    // §29.2: the mounted system snapshots of a running system over TRFS.
    .target(
      name: "TarwinUpdateLive",
      dependencies: [
        "TarwinUpdate", .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TRFS", package: "trfs"),
      ]),
    // §29.1: the update service's blocking train connection over a
    // LibTessera stream endpoint. User-space, unlike the kernel modules.
    .target(
      name: "TarwinUpdateNet",
      dependencies: [
        "TarwinUpdate", .product(name: "LibTesseraNative", package: "libtessera"),
        .product(name: "LibTesseraTarwin", package: "LibTesseraTarwin"),
      ]),
    // §29.1: the update service's download backing over a LibTessera file.
    // User-space, like the network transport.
    .target(
      name: "TarwinUpdateFiles",
      dependencies: [
        "TarwinUpdate", .product(name: "LibTesseraNative", package: "libtessera"),
        .product(name: "LibTesseraTarwin", package: "LibTesseraTarwin"),
      ]),
    // Hosted: soft reboot on the hosted machine, and its arrival.
    .target(
      name: "TarwinUpdateHosted",
      dependencies: [
        "TarwinUpdate", "TarwinUpdateAuthority",
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
      ]),
    // Hosted: signs a train with a platform key.
    .target(
      name: "TarwinTrainSigning",
      dependencies: [
        "TarwinUpdate", "TarwinUpdateAuthority", .product(name: "KCore", package: "kcore"),
        .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
      ]),
    // Hosted: publishes a train, for a server or carried media.
    .target(
      name: "TarwinTrainPublish",
      dependencies: [
        "TarwinUpdate", "TarwinUpdateAuthority", "TarwinTrainSigning",
        .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinFAT", package: "trfs"),
        .product(name: "TarwinReadOnlyFS", package: "trfs"),
      ]),
    .executableTarget(
      name: "tarwin-train-publish",
      dependencies: [
        "TarwinUpdate", "TarwinTrainPublish", "TarwinTrainSigning",
        .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
      ]),
    .executableTarget(
      name: "tarwin-update-bench",
      dependencies: [
        "TarwinUpdate", "TarwinUpdateAuthority", "TarwinTrainSigning", "TarwinUpdateHosted",
        "TarwinTrainPublish",
        "TarwinUpdateDevices", "TarwinUpdateDrivers", "TarwinUpdateProcesses", "TarwinUpdateLive",
        "TarwinUpdateNet", "TarwinUpdateFiles", "TarwinKernelImageFixture",
        .product(name: "LibTesseraNative", package: "libtessera"),
        .product(name: "LibTesseraTarwin", package: "LibTesseraTarwin"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarwinImage", package: "tarwin-image"),
        .product(name: "TRFS", package: "trfs"),
        .product(name: "TarwinTaskCore", package: "tarwin-task"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinPowerDevices", package: "tarwin-power"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarbootSet", package: "tarboot"),
        .product(name: "TarwinSecurity", package: "tarwin-security"), .product(name: "TarwinBoot", package: "tarwin-boot")]),
    // Hosted: reads the generated system-call table and digests it.
    .target(name: "TarwinCallTableSource", dependencies: ["TarwinUpdateDigest"]),
    .executableTarget(
      name: "tarwin-call-table-digest",
      dependencies: ["TarwinUpdateDigest", "TarwinCallTableSource"]),
    .executableTarget(
      name: "tarwin-changes-check",
      dependencies: ["TarwinUpdate", .product(name: "TarwinBoot", package: "tarwin-boot")]),
    // Hosted: the signed train the soft-reboot probe reboots into.
    .executableTarget(
      name: "tarwin-probe-train",
      dependencies: [
        "TarwinUpdate", "TarwinUpdateAuthority", "TarwinTrainSigning",
        .product(name: "TarbootSet", package: "tarboot"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinImage", package: "tarwin-image"),
        .product(name: "TarwinImageLink", package: "tarwin-image"),
      ]),
    // Hosted: a linked and signed kernel image, for the tests and the
    // benchmark of soft reboot's kernel admission and placement.
    .target(
      name: "TarwinKernelImageFixture",
      dependencies: [
        "TarwinTrainSigning", .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinImage", package: "tarwin-image"),
        .product(name: "TarwinImageLink", package: "tarwin-image"),
      ],
      path: "tests/KernelImageFixture"),
    .testTarget(
      name: "TarwinUpdateTests",
      dependencies: [
        "TarwinKernelImageFixture",
        "TarwinUpdate", "TarwinUpdateAuthority", "TarwinTrainSigning", "TarwinCallTableSource",
        "TarwinTrainPublish",
        "TarwinUpdateHosted", "TarwinUpdateDevices", "TarwinUpdateDrivers",
        "TarwinUpdateProcesses", "TarwinUpdateLive", "TarwinUpdateNet", "TarwinUpdateFiles",
        .product(name: "LibTesseraNative", package: "libtessera"),
        .product(name: "LibTesseraTarwin", package: "LibTesseraTarwin"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinTaskCore", package: "tarwin-task"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinDeviceKit", package: "tarwin-device"),
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinPowerDevices", package: "tarwin-power"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarbootSet", package: "tarboot"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TRFS", package: "trfs"), .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinFAT", package: "trfs"),
        .product(name: "TarwinReadOnlyFS", package: "trfs"), .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarwinImage", package: "tarwin-image"),
        .product(name: "TarwinImageLink", package: "tarwin-image"),
      ],
      path: "tests/TarwinUpdateTests"),
  ]
)
