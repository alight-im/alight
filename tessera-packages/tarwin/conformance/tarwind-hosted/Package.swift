// swift-tools-version: 6.0
import Foundation
import PackageDescription

let hosted = ProcessInfo.processInfo.environment["TARWIN_HOSTED_ROOT"] ?? "../../../tessera/build/tarwin-hosted"
let source = ProcessInfo.processInfo.environment["TARWIN_SOURCE_ROOT"] ?? "../.."
let package = Package(
  name: "TarwinHostedConformance", platforms: [.macOS("26.0")],
  dependencies: [.package(path: hosted), .package(path: "\(source)/tarwin-device")],
  targets: [.testTarget(name: "HostedConformanceTests", dependencies: [
    .product(name: "TarwindKernel", package: "tarwin-hosted"),
    .product(name: "TarwinDevice", package: "tarwin-device"),
  ])], swiftLanguageModes: [.v6])
