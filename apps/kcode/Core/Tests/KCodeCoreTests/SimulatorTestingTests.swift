import Foundation
import Testing
@testable import KCodeCore

@Suite("iOS Simulator testing")
struct SimulatorTestingTests {
  @Test func testBuildCommandBuildsEveryTestProductForTheDestination() throws {
    var request = BuildRequest(package: URL(fileURLWithPath: "/tmp/Package"))
    request.product = "Application"
    request.target = "Application"
    request.destination = try Destination(specifier: "platform=iOS Simulator,name=iPhone 17")
    let command = try SwiftPMDriver(console: .quiet).testBuildCommand(for: request)

    #expect(command.arguments.contains("--build-tests"))
    #expect(command.arguments.contains("arm64-apple-ios27.0-simulator"))
    #expect(!command.arguments.contains("--product"))
    #expect(!command.arguments.contains("--target"))
  }

  @Test func destinationSelectionPrefersAnAvailableBootedDevice() throws {
    let runtime = SimulatorInventory.Runtime(
      identifier: "runtime",
      platform: "iOS",
      version: "27.0",
      name: "iOS 27.0",
      runtimeRoot: "/tmp/runtime",
      isAvailable: true,
      supportedArchitectures: ["arm64"])
    let inventory = SimulatorInventory(
      devices: [
        "runtime": [
          .init(udid: "shutdown", name: "A Phone", state: "Shutdown", isAvailable: true),
          .init(udid: "booted", name: "B Phone", state: "Booted", isAvailable: true),
        ]
      ],
      runtimes: [runtime])
    let selection = try inventory.selection(
      for: Destination(specifier: "platform=iOS Simulator"))

    #expect(selection.udid == "booted")
    #expect(selection.runtimeRoot.path == "/tmp/runtime")
  }

  @Test func destinationSelectionHonoursTheRequestedDeviceName() throws {
    let runtime = SimulatorInventory.Runtime(
      identifier: "runtime",
      platform: "iOS",
      version: "27.0",
      name: nil,
      runtimeRoot: "/tmp/runtime",
      isAvailable: true,
      supportedArchitectures: nil)
    let inventory = SimulatorInventory(
      devices: [
        "runtime": [
          .init(udid: "first", name: "iPhone 16", state: "Booted", isAvailable: true),
          .init(udid: "second", name: "iPhone 17", state: "Shutdown", isAvailable: true),
        ]
      ],
      runtimes: [runtime])
    let selection = try inventory.selection(
      for: Destination(specifier: "platform=iOS Simulator,name=iPhone 17"))

    #expect(selection.udid == "second")
  }

  @Test func destinationSelectionRejectsADeviceOutsideTheRuntime() throws {
    let runtime = SimulatorInventory.Runtime(
      identifier: "runtime",
      platform: "iOS",
      version: "27.0",
      name: nil,
      runtimeRoot: "/tmp/runtime",
      isAvailable: true,
      supportedArchitectures: ["arm64"])
    let inventory = SimulatorInventory(
      devices: [
        "runtime": [
          .init(udid: "old", name: "iPhone 17", state: "Booted", isAvailable: true)
        ]
      ],
      runtimes: [runtime])

    #expect(throws: KCodeError.self) {
      try inventory.selection(for: Destination(specifier: "platform=iOS Simulator,OS=27.1"))
    }
  }

  @Test func bundleResolutionUsesTheDeclaredExecutableInTheFlatIOSLayout() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-simulator-bundle-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove the temporary test bundle: \(error)")
      }
    }
    let bundle = root.appending(path: "ExampleTests.xctest", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
    let plist = """
      <?xml version="1.0" encoding="UTF-8"?>
      <plist version="1.0"><dict><key>CFBundleExecutable</key><string>DeclaredRunner</string></dict></plist>
      """
    try Data(plist.utf8).write(to: bundle.appending(path: "Info.plist"))
    let executable = bundle.appending(path: "DeclaredRunner")
    try Data().write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

    let resolved = try SimulatorTestBundle(bundle: bundle)
    #expect(resolved.binary.path == executable.path)
  }

  @Test func productDiscoverySkipsABundleBuiltForAnotherPlatform() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-simulator-products-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove the temporary products: \(error)")
      }
    }
    let hostProducts = root.appending(path: "Debug", directoryHint: .isDirectory)
    let simulatorProducts = root.appending(path: "Debug-iphonesimulator", directoryHint: .isDirectory)
    try writeTestBundle(named: "HostTests", platform: 1, in: hostProducts)
    try writeTestBundle(named: "SimulatorTests", platform: 7, in: simulatorProducts)

    let bundles = try SwiftPMDriver(console: .quiet).simulatorTestBundles(
      in: [hostProducts, simulatorProducts],
      for: Destination(specifier: "platform=iOS Simulator"))

    #expect(bundles.map(\.bundle.lastPathComponent) == ["SimulatorTests.xctest"])
  }

  /// Writes the smallest well-formed thin arm64 Mach-O test bundle layout the
  /// discovery code consumes: a header, one build-version command and the
  /// executable bit. The platform value is part of the Mach-O contract.
  private func writeTestBundle(named name: String, platform: UInt32, in products: URL) throws {
    let bundle = products.appending(path: "\(name).xctest", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
    let executable = bundle.appending(path: name)
    try machOTestImage(platform: platform).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
  }

  private func machOTestImage(platform: UInt32) -> Data {
    var bytes = [UInt8](repeating: 0, count: 56)
    func write(_ value: UInt32, at offset: Int) {
      bytes[offset] = UInt8(value & 0xff)
      bytes[offset + 1] = UInt8((value >> 8) & 0xff)
      bytes[offset + 2] = UInt8((value >> 16) & 0xff)
      bytes[offset + 3] = UInt8((value >> 24) & 0xff)
    }
    write(0xfeedfacf, at: 0) // MH_MAGIC_64
    write(0x0100_000c, at: 4) // CPU_TYPE_ARM64
    write(2, at: 12) // MH_EXECUTE
    write(1, at: 16) // one load command
    write(24, at: 20) // its size
    write(0x32, at: 32) // LC_BUILD_VERSION
    write(24, at: 36)
    write(platform, at: 40)
    return Data(bytes)
  }

  @Test func simctlEnvironmentIsNamespacedForTheSpawnedChild() {
    let environment = SwiftPMDriver.simctlChildEnvironment([
      "DYLD_FRAMEWORK_PATH": "/platform/frameworks",
      "KIOS_HOST_BRIDGE": "/products/libKiosHostBridge.dylib",
    ])

    #expect(environment["SIMCTL_CHILD_DYLD_FRAMEWORK_PATH"] == "/platform/frameworks")
    #expect(environment["SIMCTL_CHILD_KIOS_HOST_BRIDGE"] == "/products/libKiosHostBridge.dylib")
    #expect(environment["DYLD_FRAMEWORK_PATH"] == nil)
  }
}
