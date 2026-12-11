import Foundation
import Testing
@testable import KCodeCore

@Suite("SDK store")
struct SDKStoreTests {
  /// A throwaway SDKs directory.
  struct Fixture {
    let root: URL
    let store: SDKStore

    init() throws {
      root = FileManager.default.temporaryDirectory
        .appending(path: "kcode-sdk-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      store = SDKStore(directory: root, console: .quiet)
    }

    /// Creates an SDK directory with `SDKSettings.klist` and optional
    /// `usr/lib/kios` modules.
    @discardableResult
    func addSDK(
      _ directory: String,
      canonicalName: String? = nil,
      platformName: String = "kios",
      moduleOverlay: Bool? = nil,
      kiosModules: [String] = []
    ) throws -> URL {
      let url = root.appending(path: directory, directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      var settings = ""
      if let canonicalName {
        settings += "    <string key=\"CanonicalName\">\(canonicalName)</string>\n"
      }
      if let moduleOverlay {
        settings += moduleOverlay
          ? "    <true key=\"KiosModuleOverlay\"/>\n"
          : "    <false key=\"KiosModuleOverlay\"/>\n"
      }
      settings += """
            <string key="DisplayName">\(directory)</string>
            <string key="ProductVersion">1.0</string>
            <string key="PlatformName">\(platformName)</string>
        """
      try Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <klist version="1">
        <dict>
        \(settings)
        </dict>
        </klist>
        """.utf8).write(to: url.appending(path: "SDKSettings.klist"))
      if !kiosModules.isEmpty {
        let modules = url.appending(path: "usr/lib/kios", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        for module in kiosModules {
          FileManager.default.createFile(
            atPath: modules.appending(path: "\(module).swiftmodule").path, contents: nil)
        }
      }
      return url
    }
  }

  @Test func findsInstalledSDKs() throws {
    let fixture = try Fixture()
    let url = try fixture.addSDK("KiOS.sdk", canonicalName: "kios")
    try fixture.addSDK("bare.sdk")

    let sdks = fixture.store.sdks()
    #expect(sdks.map(\.name) == ["kios", "bare"])
    #expect(sdks.first?.displayName == "KiOS.sdk")
    #expect(sdks.first?.version == "1.0")
    #expect(sdks.first?.platformName == "kios")

    #expect(fixture.store.find("kios")?.url == url)
    #expect(fixture.store.find(url.path)?.url == url)
    #expect(fixture.store.find("nonexistent") == nil)
  }

  @Test func toolchainSDKsComeFirst() throws {
    let fixture = try Fixture()
    // A toolchain carrying an SDK with the same canonical name as an
    // installed one resolves to the toolchain's copy.
    let toolchainURL = fixture.root.appending(path: "tc.xctoolchain", directoryHint: .isDirectory)
    let bin = toolchainURL.appending(path: "usr/bin", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let swift = bin.appending(path: "swift")
    FileManager.default.createFile(atPath: swift.path, contents: Data("#!/bin/sh\n".utf8))
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: swift.path)
    let toolchain = Toolchain(url: toolchainURL, origin: .bundled)

    let carried = toolchainURL.appending(path: "usr/lib/kios/SDKs/KiOS.sdk", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: carried, withIntermediateDirectories: true)

    try fixture.addSDK("KiOS.sdk", canonicalName: "kios")
    let resolved = fixture.store.find("KiOS", in: toolchain)
    #expect(resolved?.url == carried)
    #expect(resolved?.origin == .toolchain)
  }

  @Test func moduleOverlayJoinsTheSearchWithoutReplacingTheSysroot() throws {
    let fixture = try Fixture()
    let url = try fixture.addSDK("KiOS.sdk", canonicalName: "kios", kiosModules: ["KIOKit"])
    let driver = SwiftPMDriver(sdkStore: fixture.store, console: .quiet)

    var request = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))
    request.sdk = "kios"

    let sdk = try driver.sdk(for: request)
    #expect(sdk?.url == url)
    #expect(sdk?.isModuleOverlay == true)
    let directories = try driver.kiosModuleDirectories(for: request)
    #expect(directories.map(\.path).contains(url.appending(path: "usr/lib/kios").path))

    let command = try driver.buildCommand(for: request, kiosModules: .none)
    #expect(!command.arguments.contains("-sdk"))
    #expect(!command.arguments.contains("-isysroot"))
    #expect(!command.arguments.contains(url.path))

    request.destination = try Destination(specifier: "platform=macOS,variant=Mac Catalyst")
    let settings = try driver.buildSettings(
      for: request,
      manifest: PackageManifest(name: "P", products: [], targets: [], dependencies: nil))
    #expect(!settings.contains { $0.0 == "SDKROOT" && $0.1 == url.path })
    #expect(settings.contains { $0.0 == "PLATFORM_NAME" && $0.1 == "Mac Catalyst" })
  }

  @Test func unfinishedKiosModuleTreeIsAnOverlayRatherThanASysroot() throws {
    let fixture = try Fixture()
    let url = fixture.root.appending(path: "KiOS.sdk", directoryHint: .isDirectory)
    let modules = url.appending(path: "usr/lib/kios", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
    FileManager.default.createFile(
      atPath: modules.appending(path: "KIOKit.swiftmodule").path, contents: nil)
    let driver = SwiftPMDriver(sdkStore: fixture.store, console: .quiet)

    var request = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))
    request.sdk = url.path

    #expect(try driver.sdk(for: request)?.isModuleOverlay == true)
    #expect(try driver.kiosModuleDirectories(for: request).map(\.path).contains(modules.path))
    var canonical = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))
    canonical.sdk = "kios"
    #expect(try driver.sdk(for: canonical)?.url == url)
    let automatic = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))
    #expect(try driver.sdk(for: automatic, environment: [:])?.url == url)
    let command = try driver.buildCommand(for: request, kiosModules: .none)
    #expect(!command.arguments.contains("-sdk"))
    #expect(!command.arguments.contains("-isysroot"))
    #expect(!command.arguments.contains(url.path))
  }

  @Test func installedKiosOverlayAppliesAutomatically() throws {
    let fixture = try Fixture()
    let url = try fixture.addSDK(
      "KiOS.sdk", canonicalName: "kios", moduleOverlay: true,
      kiosModules: ["KIOKit"])
    let driver = SwiftPMDriver(sdkStore: fixture.store, console: .quiet)
    let request = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))

    #expect(try driver.sdk(for: request, environment: [:])?.url == url)
    let directories = try driver.kiosModuleDirectories(for: request)
    #expect(directories.map(\.path).contains(url.appending(path: "usr/lib/kios").path))
  }

  @Test func explicitSDKAndNoKiosBeatAutomaticOverlay() throws {
    let fixture = try Fixture()
    try fixture.addSDK("KiOS.sdk", canonicalName: "kios", moduleOverlay: true)
    let explicit = try fixture.addSDK(
      "Explicit.sdk", canonicalName: "explicit", platformName: "iphoneos",
      moduleOverlay: false)
    let driver = SwiftPMDriver(sdkStore: fixture.store, console: .quiet)

    var named = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))
    named.sdk = "explicit"
    #expect(try driver.sdk(for: named, environment: [:])?.url == explicit)

    let environmentNamed = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))
    #expect(try driver.sdk(
      for: environmentNamed, environment: ["KCODE_SDK": "explicit"])?.url == explicit)

    var disabled = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))
    disabled.kiosAliasing = false
    #expect(try driver.sdk(for: disabled, environment: [:]) == nil)
  }

  @Test func sysrootSDKStillSuppliesSDKFlags() throws {
    let fixture = try Fixture()
    let url = try fixture.addSDK(
      "iPhoneOS.sdk", canonicalName: "iphoneos", platformName: "iphoneos",
      moduleOverlay: false)
    try FileManager.default.createDirectory(
      at: url.appending(path: "System", directoryHint: .isDirectory),
      withIntermediateDirectories: true)
    let driver = SwiftPMDriver(sdkStore: fixture.store, console: .quiet)

    var request = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))
    request.sdk = "iphoneos"

    #expect(try driver.sdk(for: request)?.isModuleOverlay == false)
    let command = try driver.buildCommand(for: request, kiosModules: .none)
    #expect(command.arguments.contains("-sdk"))
    #expect(command.arguments.contains(url.path))
    #expect(command.arguments.contains("-isysroot"))
  }

  @Test func crossBuildResolvesTheTriplesModuleFolder() throws {
    let fixture = try Fixture()
    let url = try fixture.addSDK("KiOS.sdk", canonicalName: "kios", kiosModules: ["KIOKit"])
    // A `kcode kios build --destination` SDK keeps each platform's
    // modules in `usr/lib/kios/<triple>`.
    let triple = "arm64-apple-ios27.0-macabi"
    let perPlatform = url.appending(path: "usr/lib/kios/\(triple)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: perPlatform, withIntermediateDirectories: true)
    FileManager.default.createFile(
      atPath: perPlatform.appending(path: "KIOKit.swiftmodule").path, contents: nil)
    let driver = SwiftPMDriver(sdkStore: fixture.store, console: .quiet)

    var cross = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))
    cross.sdk = "kios"
    cross.destination = try Destination(specifier: "platform=macOS,variant=Mac Catalyst")
    #expect(try driver.kiosModuleDirectories(for: cross).map(\.path).contains(perPlatform.path))
    // The flat folder's host modules cannot satisfy a cross compile.
    #expect(try !driver.kiosModuleDirectories(for: cross)
      .map(\.path).contains(url.appending(path: "usr/lib/kios").path))
    // A destination the SDK holds no modules for does not substitute the
    // host set: those modules record the host target and cannot satisfy
    // the cross compile.
    var device = cross
    device.destination = try Destination(specifier: "platform=iOS")
    #expect(try !driver.kiosModuleDirectories(for: device)
      .map(\.path).contains(url.appending(path: "usr/lib/kios").path))
  }

  @Test func unknownSDKIsAnError() throws {
    let fixture = try Fixture()
    let driver = SwiftPMDriver(sdkStore: fixture.store, console: .quiet)
    var request = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))
    request.sdk = "nosuch"
    #expect(throws: KCodeError.self) {
      try driver.sdk(for: request)
    }
  }

  @Test func directoriesCompareByIdentity() throws {
    let fixture = try Fixture()
    let other = fixture.root.appending(path: "other", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)

    #expect(Directories.same(fixture.root, fixture.root))
    // A case-variant spelling is the same directory on the default
    // (case-insensitive) filesystem.
    #expect(Directories.same(
      fixture.root,
      URL(fileURLWithPath: fixture.root.path.lowercased())))
    #expect(!Directories.same(fixture.root, other))
    #expect(!Directories.same(
      fixture.root,
      URL(fileURLWithPath: "/definitely/missing-\(UUID().uuidString)")))
  }
}
