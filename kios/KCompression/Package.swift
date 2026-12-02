// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "KCompression",
    platforms: [.macOS("13.0"), .iOS("16.0"), .macCatalyst("16.0")],
    products: [
        .library(name: "KCompression", targets: ["KCompression"]),
    ],
    targets: [
        .target(name: "KCompression", path: "Sources/KCompression"),
        .executableTarget(name: "KCompressionBenchmark", dependencies: ["KCompression"], path: "Sources/KCompressionBenchmark"),
        .testTarget(
            name: "KCompressionTests", dependencies: ["KCompression"], path: "Tests/KCompressionTests",
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
