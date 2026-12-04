import Foundation
import Testing
@testable import KCodeCore

@Suite("Destination module layout")
struct DestinationModuleLayoutTests {
  @Test func sdkModulesAreScopedByTargetTriple() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-module-layout-\(UUID().uuidString)", directoryHint: .isDirectory)
    let sdk = root.appending(path: "KiOS.sdk", directoryHint: .isDirectory)
    let destination = try Destination(specifier: "platform=macOS,variant=Mac Catalyst")

    #expect(KiosTree.kiosModuleDirectory(in: sdk, for: nil)
      == sdk.appending(path: "usr/lib/kios", directoryHint: .isDirectory))
    #expect(KiosTree.kiosModuleDirectory(in: sdk, for: destination)
      == sdk.appending(
        path: "usr/lib/kios/arm64-apple-ios27.0-macabi", directoryHint: .isDirectory))

    let value = SDK(url: sdk, origin: .installed)
    #expect(value.kiosModules(for: nil) == value.kiosModules)
    #expect(value.kiosModules(for: destination)
      == value.kiosModules.appending(
        path: "arm64-apple-ios27.0-macabi", directoryHint: .isDirectory))
  }

  @Test func crossBuildDoesNotResolveTheSDKsHostModules() throws {
    let fixture = try SDKStoreTests.Fixture()
    let sdkURL = try fixture.addSDK("KiOS.sdk", canonicalName: "kios", kiosModules: ["KIOKit"])
    let sdk = SDK(url: sdkURL, origin: .installed)
    let driver = SwiftPMDriver(sdkStore: fixture.store, console: .quiet)
    var request = BuildRequest(
      package: fixture.root.appending(path: "Package", directoryHint: .isDirectory))
    request.sdk = "kios"
    request.destination = try Destination(specifier: "platform=macOS,variant=Mac Catalyst")

    let directories = try driver.kiosModuleDirectories(for: request)
    #expect(!directories.contains(sdk.kiosModules))
  }

  @Test func crossBuildResolvesItsOwnSDKModules() throws {
    let fixture = try SDKStoreTests.Fixture()
    let sdkURL = try fixture.addSDK("KiOS.sdk", canonicalName: "kios")
    let sdk = SDK(url: sdkURL, origin: .installed)
    let destination = try Destination(specifier: "platform=macOS,variant=Mac Catalyst")
    let modules = sdk.kiosModules(for: destination)
    try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
    FileManager.default.createFile(
      atPath: modules.appending(path: "KIOKit.swiftmodule").path, contents: nil)

    let driver = SwiftPMDriver(sdkStore: fixture.store, console: .quiet)
    var request = BuildRequest(
      package: fixture.root.appending(path: "Package", directoryHint: .isDirectory))
    request.sdk = "kios"
    request.destination = destination

    #expect(try driver.kiosModuleDirectories(for: request).contains(modules))
  }

  @Test func emptyModuleDirectoriesAreNotModuleSets() throws {
    let fixture = try SDKStoreTests.Fixture()
    let sdkURL = try fixture.addSDK("KiOS.sdk", canonicalName: "kios")
    let sdk = SDK(url: sdkURL, origin: .installed)
    let destination = try Destination(specifier: "platform=macOS,variant=Mac Catalyst")
    let modules = sdk.kiosModules(for: destination)
    try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)

    let driver = SwiftPMDriver(sdkStore: fixture.store, console: .quiet)
    var request = BuildRequest(
      package: fixture.root.appending(path: "Package", directoryHint: .isDirectory))
    request.sdk = "kios"
    request.destination = destination

    // A failed or not-yet-run framework-set build can leave this directory
    // shape behind. It must not masquerade as a module set: the compile
    // would otherwise fall back to the platform's Apple modules silently.
    #expect(try !driver.kiosModuleDirectories(for: request).contains(modules))

    FileManager.default.createFile(
      atPath: modules.appending(path: "KIOKit.swiftmodule").path, contents: nil)
    #expect(try driver.kiosModuleDirectories(for: request).contains(modules))
  }
}
