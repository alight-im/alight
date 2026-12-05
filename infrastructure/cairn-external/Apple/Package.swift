// swift-tools-version: 6.4
import PackageDescription

let package = Package(
  name: "CairnFileSystemExternal",
  platforms: [.macOS(.v26)],
  products: [
    .executable(name: "CairnFileSystem", targets: ["CairnFileSystemExternalApp"]),
  ],
  dependencies: [.package(path: "..")],
  targets: [
    .executableTarget(
      name: "CairnFileSystemExternalApp",
      dependencies: [.product(name: "CairnExternalFramework", package: "cairn-external")],
      linkerSettings: [
        .unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"], .when(platforms: [.macOS]))
      ]
    ),
  ]
)
