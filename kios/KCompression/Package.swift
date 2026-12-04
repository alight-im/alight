// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "KCompression",
    platforms: [.macOS("27.0"), .iOS("27.0"), .macCatalyst("27.0")],
    products: [
        .library(name: "KCompression", targets: ["KCompression"]),
    ],
    targets: [
        .target(name: "KCompression", path: "Sources/KCompression", swiftSettings: [.unsafeFlags(["-enable-library-evolution"])]),
        .executableTarget(name: "KCompressionBenchmark", dependencies: ["KCompression"], path: "Sources/KCompressionBenchmark"),
        .testTarget(
            name: "KCompressionTests", dependencies: ["KCompression"], path: "Tests/KCompressionTests",
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
