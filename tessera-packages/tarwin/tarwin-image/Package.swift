// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinImage",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinImage", targets: ["TarwinImage"]),
    .library(name: "TarwinImageLink", targets: ["TarwinImageLink"]),
    .executable(name: "tarwin-image-link", targets: ["tarwin-image-link"]),
    .executable(name: "tarwin-image-sign", targets: ["tarwin-image-sign"]),
    .executable(name: "tarwin-image-finalize", targets: ["tarwin-image-finalize"]),
    .executable(name: "tarwin-image-bootsign", targets: ["tarwin-image-bootsign"]),
    .executable(name: "tarwin-image-bootconfig", targets: ["tarwin-image-bootconfig"]),
    .executable(name: "tarwin-image-compose", targets: ["tarwin-image-compose"]),
    .executable(name: "tarwin-image-stage", targets: ["tarwin-image-stage"]),
    .executable(name: "tarwin-image-verify", targets: ["tarwin-image-verify"]),
  ],
  dependencies: [
    .package(path: "../kcore"),
    .package(path: "../tarwin-loader"),
    .package(name: "TarwinLoaderLinking", path: "../tarwin-loader/linking"),
    .package(path: "../tarboot"),
    .package(path: "../tarwin-boot"),
    .package(path: "../tarwin-security"),
  ],
  targets: [
    // Kernel-linkable: no allocation, no Foundation. Compiled into the kernel
    // image itself and into tarboot's placement composition. Tarwin section
    // 8.1 rule 1: compiled with strict memory safety.
    .target(name: "TarwinImage", swiftSettings: [.strictMemorySafety()]),
    // Hosted: turns a statically linked position-independent ELF into a
    // Tessera-profile kernel image.
    .target(
      name: "TarwinImageLink",
      dependencies: [
        "TarwinImage",
        .product(name: "KCore", package: "kcore"),
        .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarbootSet", package: "tarboot"),
        .product(name: "TarwinLoader", package: "tarwin-loader"),
        .product(name: "TarwinLoaderLinking", package: "TarwinLoaderLinking"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
      ]),
    .executableTarget(name: "tarwin-image-link", dependencies: ["TarwinImageLink"]),
    // Hosted: adds the signature note to a linked image; holds no key.
    .executableTarget(name: "tarwin-image-sign", dependencies: ["TarwinImageLink"]),
    // Hosted: adds finalization note 6 to a verified unsigned image; holds no key.
    .executableTarget(name: "tarwin-image-finalize", dependencies: ["TarwinImageLink"]),
    // Hosted: signs a boot-set archive with its detached TSG1 envelope;
    // holds no key.
    .executableTarget(
      name: "tarwin-image-bootsign",
      dependencies: ["TarwinImageHost", "TarwinImageLink"]),
    // Hosted: produces the canonical boot.json member under the exact signer
    // policy tarboot will use; holds no key.
    .executableTarget(
      name: "tarwin-image-bootconfig",
      dependencies: [
        "TarwinImageLink",
        .product(name: "Tarboot", package: "tarboot"),
      ]),
    // Hosted: composes a complete boot set only after its archive inventory
    // and native-image roles verify.
    .executableTarget(
      name: "tarwin-image-compose",
      dependencies: [
        "TarwinImage", "TarwinImageHost", "TarwinImageLink",
        .product(name: "TarbootSet", package: "tarboot"),
      ]),
    // Hosted artifact-file access shared by the signing, composition,
    // verification and staging commands. The proof libraries stay independent
    // of file-system IO; this target is the file boundary over them.
    .target(
      name: "TarwinImageHost",
      dependencies: [
        "TarwinImage", "TarwinImageLink", "TarwinImageStage",
        .product(name: "KCore", package: "kcore"),
        .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarbootSet", package: "tarboot"),
      ]),
    // Hosted verifier command implementation, separated from process entry so
    // release fixtures exercise the exact command behavior in tests.
    .target(
      name: "TarwinImageVerify",
      dependencies: [
        "TarwinImage", "TarwinImageHost", "TarwinImageLink",
        .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarwinLoader", package: "tarwin-loader"),
      ]),
    // Hosted: verifies a linked or signed image against the loader's own
    // consumer inspections and reports exactly what verification established.
    .executableTarget(
      name: "tarwin-image-verify",
      dependencies: ["TarwinImageVerify"]),
    // Hosted staging artifact proofs shared by the tool and its tests.
    .target(
      name: "TarwinImageStage",
      dependencies: [
        "TarwinImage", "TarwinImageLink",
        .product(name: "KCore", package: "kcore"),
        .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
      ]),
    // Hosted: stages a kernel image into a flat memory image the way tarboot
    // hands it off, for booting a linked kernel under an emulator.
    .executableTarget(
      name: "tarwin-image-stage",
      dependencies: [
        "TarwinImage", "TarwinImageHost", "TarwinImageLink", "TarwinImageStage",
        .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
      ]),
    .testTarget(
      name: "TarwinImageTests", dependencies: ["TarwinImage"], path: "tests/TarwinImageTests"),
    .testTarget(
      name: "TarwinImageLinkTests",
      dependencies: [
        "TarwinImage", "TarwinImageHost", "TarwinImageLink", "TarwinImageStage",
        "TarwinImageVerify",
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinLoader", package: "tarwin-loader"),
        .product(name: "Tarboot", package: "tarboot"),
        .product(name: "TarbootSet", package: "tarboot"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
      ],
      path: "tests/TarwinImageLinkTests",
      resources: [.copy("TestSigningChain.json")]),
  ],
  swiftLanguageModes: [.v6]
)
