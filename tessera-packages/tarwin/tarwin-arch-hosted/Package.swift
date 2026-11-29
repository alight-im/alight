// swift-tools-version: 6.0
import PackageDescription

var targets: [Target] = []

#if os(macOS)
targets += [
  .target(name: "CHostDarwin", exclude: ["HostedException.defs"]),
  .target(name: "TarwinArchHosted", dependencies: ["CHostDarwin"]),
  .executableTarget(name: "HostedExceptionProbe", dependencies: ["TarwinArchHosted", "CHostDarwin"]),
  .testTarget(name: "TarwinArchHostedTests", dependencies: ["TarwinArchHosted", "HostedExceptionProbe"]),
]
#elseif os(Linux)
targets += [
  .target(name: "CHostLinux"),
  .target(name: "TarwinArchHosted", dependencies: ["CHostLinux"]),
  .testTarget(name: "TarwinArchHostedTests", dependencies: ["TarwinArchHosted"]),
]
#endif

let package = Package(
  name: "TarwinArchHosted", platforms: [.macOS(.v15)],
  products: [.library(name: "TarwinArchHosted", targets: ["TarwinArchHosted"])],
  targets: targets,
  swiftLanguageModes: [.v6])
