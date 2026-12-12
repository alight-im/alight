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

  @Test func thePackageStoreKitConfigurationBecomesTheHarnessSelection() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-storekit-runtime-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    let package = root.appending(path: "Package", directoryHint: .isDirectory)
    let configuration = package.appending(path: "StoreKitConfiguration/App/Store/Products.storekit")
    try FileManager.default.createDirectory(
      at: configuration.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: configuration)

    let runtime = try KiosRuntimeEnvironment(
      kiosTree: nil,
      products: root.appending(path: "products", directoryHint: .isDirectory),
      package: package,
      environment: [:])

    #expect(
      runtime.variables[KiosRuntimeEnvironment.storeKitConfigurationEnvironmentKey]
        == configuration.standardizedFileURL.path)
  }

  @Test func explicitAndAmbiguousStoreKitSelectionsAreNotReplaced() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-storekit-ambiguous-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    let package = root.appending(path: "Package", directoryHint: .isDirectory)
    let configurations = package.appending(path: "StoreKitConfiguration", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: configurations, withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: configurations.appending(path: "One.storekit"))
    try Data("{}".utf8).write(to: configurations.appending(path: "Two.storekit"))
    let explicit = root.appending(path: "Explicit.storekit").path

    let explicitRuntime = try KiosRuntimeEnvironment(
      kiosTree: nil,
      products: root.appending(path: "products", directoryHint: .isDirectory),
      package: package,
      environment: [KiosRuntimeEnvironment.storeKitConfigurationEnvironmentKey: explicit])
    let ambiguousRuntime = try KiosRuntimeEnvironment(
      kiosTree: nil,
      products: root.appending(path: "products", directoryHint: .isDirectory),
      package: package,
      environment: [:])

    #expect(explicitRuntime.variables[KiosRuntimeEnvironment.storeKitConfigurationEnvironmentKey] == nil)
    #expect(ambiguousRuntime.variables[KiosRuntimeEnvironment.storeKitConfigurationEnvironmentKey] == nil)
  }

  @Test func coreGlyphsDiscoveryUsesAnInstalledIOSRuntimeCatalog() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-coreglyphs-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    let developer = root.appending(path: "Developer", directoryHint: .isDirectory)
    let catalog = developer.appending(path:
      "Platforms/iPhoneOS.platform/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS.simruntime/Contents/Resources/RuntimeRoot/System/Library/CoreServices/CoreGlyphs.bundle/Assets.car")
    try FileManager.default.createDirectory(
      at: catalog.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("catalog".utf8).write(to: catalog)

    #expect(
      KiosRuntimeEnvironment.firstExistingCoreGlyphsCatalog(
        developerDirectory: developer,
        volumesRoot: root.appending(path: "empty-volumes", directoryHint: .isDirectory)) == catalog.path)
    #expect(KiosRuntimeEnvironment.coreGlyphsCatalog(
      destination: Destination(platform: .macOS), environment: [:]) == nil)
    #expect(KiosRuntimeEnvironment.coreGlyphsCatalog(
      destination: Destination(platform: .macCatalyst),
      environment: ["KIOS_SYMBOL_CATALOG": "/chosen/Assets.car"]) == nil)
  }

  @Test func coreGlyphsDiscoveryFallsBackToMountedRuntimeVolumes() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-coreglyphs-volume-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    let volumes = root.appending(path: "Volumes", directoryHint: .isDirectory)
    let catalog = volumes.appending(path:
      "iOS_27A100/System/Library/CoreServices/CoreGlyphs.bundle/Assets.car")
    try FileManager.default.createDirectory(
      at: catalog.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("catalog".utf8).write(to: catalog)

    #expect(
      KiosRuntimeEnvironment.firstExistingCoreGlyphsCatalog(
        developerDirectory: nil, volumesRoot: volumes) == catalog.path)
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

  @Test func catalystDiscoveryUsesCatalystProductsRatherThanTheFlatHostLibrary() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-host-bridge-catalyst-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    let scratch = root.appending(path: "Tools/KiosHostBridge/.build", directoryHint: .isDirectory)
    let flatHost = scratch.appending(path: "debug/\(testLibraryName)")
    let catalyst = scratch.appending(path: "arm64-apple-ios-macabi/debug/\(testLibraryName)")
    for bridge in [flatHost, catalyst] {
      try FileManager.default.createDirectory(
        at: bridge.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data("library".utf8).write(to: bridge)
    }
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 300)], ofItemAtPath: flatHost.path)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: catalyst.path)

    let discovered = try KiosRuntimeEnvironment.hostBridge(
      in: root, destination: Destination(platform: .macCatalyst))
    #expect(discovered?.path == catalyst.path)
    #expect(KiosRuntimeEnvironment.versionlessTriple("arm64-apple-ios27.0-macabi") == "arm64-apple-ios-macabi")
  }

  @Test func hostDiscoveryDoesNotTreatCatalystProductsAsHostProducts() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-host-bridge-platforms-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    let scratch = root.appending(path: "Tools/KiosHostBridge/.build", directoryHint: .isDirectory)
    let host = scratch.appending(
      path: "native-xcode/\(testTriple(testArchitecture))/debug/\(testLibraryName)")
    let catalyst = scratch.appending(
      path: "native-xcode/\(testArchitecture)-apple-ios-macabi/debug/\(testLibraryName)")
    for bridge in [host, catalyst] {
      try FileManager.default.createDirectory(
        at: bridge.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data("library".utf8).write(to: bridge)
    }
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: host.path)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 300)], ofItemAtPath: catalyst.path)

    #expect(try KiosRuntimeEnvironment.hostBridge(in: root)?.path == host.path)

    var crossArchitecture = Destination(platform: .macOS)
    crossArchitecture.arch = testArchitecture == "arm64" ? "x86_64" : "arm64"
    #expect(!KiosRuntimeEnvironment.flatHostProductsAreCompatible(for: crossArchitecture))
    var hostArchitecture = Destination(platform: .macOS)
    hostArchitecture.arch = testArchitecture
    #expect(KiosRuntimeEnvironment.flatHostProductsAreCompatible(for: hostArchitecture))
  }

  @Test func hostBridgeRequestsBuildTheBoundaryAgainstTheHostSDK() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-host-bridge-request-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    let framework = root.appending(path: "kios/KFixture", directoryHint: .isDirectory)
    let bridgePackage = root.appending(path: "kios/Tools/KiosHostBridge", directoryHint: .isDirectory)
    for package in [framework, bridgePackage] {
      try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
      try Data("// swift-tools-version: 6.4\nimport PackageDescription\n".utf8)
        .write(to: package.appending(path: "Package.swift"))
    }
    let tree = try #require(KiosTree(at: root.appending(path: "kios", directoryHint: .isDirectory)))
    var request = BuildRequest(package: root.appending(path: "app", directoryHint: .isDirectory))
    request.destination = Destination(platform: .macCatalyst)
    request.buildSystem = .native
    request.toolchain = "pinned"
    request.derivedData = root.appending(path: "derived", directoryHint: .isDirectory)

    let bridge = try #require(SwiftPMDriver.hostBridgeRequest(for: request, in: tree))
    #expect(bridge.package.path == bridgePackage.path)
    #expect(bridge.product == "KiosHostBridge")
    #expect(bridge.destination == request.destination)
    #expect(bridge.buildSystem == .native)
    #expect(bridge.toolchain == "pinned")
    #expect(bridge.derivedData?.path == root.appending(path: "derived/KiosHostBridge").path)
    #expect(!bridge.kiosAliasing)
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

  @Test func hostBridgeDiscoveryMatchesTheRunDestination() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-host-bridge-variants-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    let scratch = root.appending(path: "Tools/KiosHostBridge/.build", directoryHint: .isDirectory)
    let host = scratch.appending(path: "debug/\(testLibraryName)")
    let catalyst = scratch.appending(path: "out/Products/Debug-maccatalyst/\(testLibraryName)")
    let simulator = scratch.appending(path: "out/Products/Debug-iphonesimulator/\(testLibraryName)")
    for bridge in [host, catalyst, simulator] {
      try FileManager.default.createDirectory(
        at: bridge.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data("library".utf8).write(to: bridge)
    }

    let catalystDestination = try Destination(specifier: "platform=macOS,variant=Mac Catalyst")
    let simulatorDestination = try Destination(specifier: "platform=iOS Simulator")
    #expect(try KiosRuntimeEnvironment.hostBridge(in: root)?.path == host.path)
    #expect(try KiosRuntimeEnvironment.hostBridge(in: root, destination: catalystDestination)?.path == catalyst.path)
    #expect(try KiosRuntimeEnvironment.hostBridge(in: root, destination: simulatorDestination)?.path == simulator.path)
  }

  @Test func hostBridgeBuildIsSeparateButTargetsTheRun() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-host-bridge-request-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    let framework = root.appending(path: "kios/KFixture", directoryHint: .isDirectory)
    let bridgePackage = root.appending(path: "kios/Tools/KiosHostBridge", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: framework, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: bridgePackage, withIntermediateDirectories: true)
    try Data("// swift-tools-version: 6.4\nimport PackageDescription\nlet package = Package(name: \"KFixture\")\n".utf8)
      .write(to: framework.appending(path: "Package.swift"))
    try Data("// swift-tools-version: 6.4\nimport PackageDescription\nlet package = Package(name: \"KiosHostBridge\")\n".utf8)
      .write(to: bridgePackage.appending(path: "Package.swift"))
    let tree = try #require(KiosTree(at: root.appending(path: "kios", directoryHint: .isDirectory)))
    var request = BuildRequest(
      package: root.appending(path: "apps/App", directoryHint: .isDirectory),
      configuration: .release)
    request.buildSystem = .native
    request.destination = try Destination(specifier: "platform=macOS,variant=Mac Catalyst")
    request.sdk = "kios"
    request.product = "Harmony"
    request.target = "HarmonyAppMain"
    request.kiosAliasing = true
    request.kiosModules = root.appending(path: "modules", directoryHint: .isDirectory)
    request.extraSwiftFlags = ["-Xswiftc", "-DAPP_ONLY"]
    request.derivedData = root.appending(path: "app-scratch", directoryHint: .isDirectory)
    request.automaticallyResolveDependencies = true
    request.toolchain = "target-toolchain"
    request.customAliases = ["SwiftUI": "KwiftUI"]

    let bridge = try #require(SwiftPMDriver.hostBridgeRequest(for: request, in: tree))

    #expect(bridge.package == tree.url.appending(path: "Tools/KiosHostBridge", directoryHint: .isDirectory))
    #expect(bridge.configuration == .release)
    #expect(bridge.buildSystem == .native)
    #expect(bridge.destination == request.destination)
    #expect(bridge.sdk == nil)
    #expect(bridge.product == "KiosHostBridge")
    #expect(bridge.target == nil)
    #expect(bridge.toolchain == request.toolchain)
    #expect(!bridge.kiosAliasing)
    #expect(bridge.kiosModules == nil)
    #expect(bridge.extraSwiftFlags.isEmpty)
    #expect(
      bridge.derivedData
        == request.derivedData?.appending(path: "KiosHostBridge", directoryHint: .isDirectory))
    #expect(!bridge.automaticallyResolveDependencies)
    #expect(bridge.customAliases.isEmpty)
  }

  @Test func catalystProductsCorrectionDoesNotNeedExistingProducts() throws {
    var request = BuildRequest(package: URL(fileURLWithPath: "/tmp/package"), configuration: .release)
    request.destination = try Destination(specifier: "platform=macOS,variant=Mac Catalyst")
    let root = FileManager.default.temporaryDirectory
    let swiftBuildAnswer = root.appending(path: "out/Products/Release", directoryHint: .isDirectory)
    let nativeAnswer = root.appending(path: "arm64-apple-ios-macabi/debug", directoryHint: .isDirectory)

    #expect(
      SwiftPMDriver.correctedProductsPath(swiftBuildAnswer, for: request)
        == root.appending(path: "out/Products/Release-maccatalyst", directoryHint: .isDirectory))
    #expect(SwiftPMDriver.correctedProductsPath(nativeAnswer, for: request) == nativeAnswer)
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
