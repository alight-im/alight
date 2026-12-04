import Foundation
import Testing
@testable import KCodeCore

@Suite("KiOS runtime environment")
struct KiosRuntimeEnvironmentTests {
  @Test func productsBecomeTheDefaultResourceBundleLocation() throws {
    let products = FileManager.default.temporaryDirectory
      .appending(path: "kcode-runtime-products", directoryHint: .isDirectory)
    let runtime = try KiosRuntimeEnvironment(
      kiosTree: nil,
      products: products,
      environment: ["PACKAGE_RESOURCE_BUNDLE_PATH": ""])

    #expect(runtime.variables["PACKAGE_RESOURCE_BUNDLE_PATH"] == products.path)
    #expect(runtime.variables["KIOS_HOST_BRIDGE"] == nil)
  }

  @Test func explicitRuntimeLocationsWin() throws {
    let base = FileManager.default.temporaryDirectory
    let products = base.appending(path: "kcode-runtime-products", directoryHint: .isDirectory)
    let explicitBridge = base.appending(path: "explicit-host-bridge.dylib").path
    let explicitResources = base.appending(path: "explicit-resources", directoryHint: .isDirectory).path
    let runtime = try KiosRuntimeEnvironment(
      kiosTree: nil,
      products: products,
      environment: [
        "KIOS_HOST_BRIDGE": explicitBridge,
        "PACKAGE_RESOURCE_BUNDLE_PATH": explicitResources,
      ])

    #expect(runtime.variables["KIOS_HOST_BRIDGE"] == nil)
    #expect(runtime.variables["PACKAGE_RESOURCE_BUNDLE_PATH"] == nil)
  }

  @Test func hostBridgeDiscoveryUsesTheNewestLibraryForThisHost() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-host-bridge-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    let scratch = root.appending(path: "Tools/KiosHostBridge/.build", directoryHint: .isDirectory)
    let architecture = testArchitecture
    let wrongArchitecture = architecture == "arm64" ? "x86_64" : "arm64"
    let defaultBridge = scratch
      .appending(path: "debug/\(testLibraryName)")
    let nativeBridge = scratch
      .appending(path: "native-xcode/\(testTriple(architecture))/debug/\(testLibraryName)")
    let otherArchitectureBridge = scratch
      .appending(path: "native-xcode/\(testTriple(wrongArchitecture))/debug/\(testLibraryName)")
    for bridge in [defaultBridge, nativeBridge, otherArchitectureBridge] {
      try FileManager.default.createDirectory(
        at: bridge.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data("library".utf8).write(to: bridge)
    }
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: defaultBridge.path)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 200)], ofItemAtPath: nativeBridge.path)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 300)], ofItemAtPath: otherArchitectureBridge.path)

    #expect(try KiosRuntimeEnvironment.hostBridge(in: root)?.path == nativeBridge.path)
  }

  @Test func driverComposesRuntimeEnvironmentFromThePackagesTree() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-runtime-tree-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    let framework = root.appending(path: "kios/KFixture", directoryHint: .isDirectory)
    let package = root.appending(path: "apps/App", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: framework, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    try Data("// swift-tools-version: 6.4\nimport PackageDescription\nlet package = Package(name: \"KFixture\")\n".utf8)
      .write(to: framework.appending(path: "Package.swift"))
    try Data("// swift-tools-version: 6.4\nimport PackageDescription\nlet package = Package(name: \"App\")\n".utf8)
      .write(to: package.appending(path: "Package.swift"))
    let bridge = root.appending(
      path: "kios/Tools/KiosHostBridge/.build/debug/\(testLibraryName)")
    try FileManager.default.createDirectory(
      at: bridge.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("library".utf8).write(to: bridge)
    let products = root.appending(path: "products", directoryHint: .isDirectory)
    var request = BuildRequest(package: package)
    request.kiosAliasing = true

    let environment = try SwiftPMDriver(console: .quiet)
      .kiosRuntimeEnvironment(for: request, products: products)

    #expect(environment["PACKAGE_RESOURCE_BUNDLE_PATH"] == products.path)
    #expect(environment["KIOS_HOST_BRIDGE"] == bridge.path)
  }

  /// The library spelling the platform of the test process uses.
  private var testLibraryName: String {
    #if os(Windows)
    return "KiosHostBridge.dll"
    #elseif canImport(Darwin)
    return "libKiosHostBridge.dylib"
    #else
    return "libKiosHostBridge.so"
    #endif
  }

  /// A products triple for this test platform and `architecture`.
  private func testTriple(_ architecture: String) -> String {
    #if os(Windows)
    return "\(architecture)-unknown-windows-msvc"
    #elseif os(Android)
    return "\(architecture)-unknown-linux-android"
    #elseif os(Linux)
    return "\(architecture)-unknown-linux-gnu"
    #elseif canImport(Darwin)
    return "\(architecture)-apple-macosx"
    #elseif os(WASI)
    return "\(architecture)-unknown-wasi"
    #else
    return "\(architecture)-unknown-host"
    #endif
  }

  /// The architecture the test process itself runs on, used only to make
  /// the triple fixture match the process under test.
  private var testArchitecture: String {
    #if arch(arm64)
    return "arm64"
    #elseif arch(x86_64)
    return "x86_64"
    #elseif arch(wasm32)
    return "wasm32"
    #else
    return "unknown"
    #endif
  }
}
