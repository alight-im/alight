// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "KiraDiagnosticsGenerator",
    products: [.executable(name: "kira-diagnostics", targets: ["DiagnosticsGenerator"])],
    targets: [
        .target(name: "DiagnosticsGeneratorCore"),
        .executableTarget(name: "DiagnosticsGenerator", dependencies: ["DiagnosticsGeneratorCore"]),
        .testTarget(name: "DiagnosticsGeneratorCoreTests", dependencies: ["DiagnosticsGeneratorCore"]),
    ]
)
