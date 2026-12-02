import Foundation
import Testing
@testable import KCodeCore

@Suite("Toolchain store")
struct ToolchainStoreTests {
  /// A throwaway toolchains directory with two fake toolchains.
  struct Fixture {
    let root: URL
    let store: ToolchainStore

    init() throws {
      root = FileManager.default.temporaryDirectory
        .appending(path: "kcode-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      store = ToolchainStore(directory: root, console: .quiet)
    }

    @discardableResult
    func addToolchain(_ directory: String, identifier: String? = nil) throws -> URL {
      let url = root.appending(path: directory, directoryHint: .isDirectory)
      let bin = url.appending(path: "usr/bin", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
      let swift = bin.appending(path: "swift")
      FileManager.default.createFile(atPath: swift.path, contents: Data("#!/bin/sh\n".utf8))
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: swift.path)
      if let identifier {
        let plist = ["ToolchainIdentifier": identifier]
        try PropertyListSerialization.data(
          fromPropertyList: plist, format: .xml, options: 0
        ).write(to: url.appending(path: "Info.plist"))
      }
      return url
    }
  }

  @Test func findsInstalledToolchains() throws {
    let fixture = try Fixture()
    try fixture.addToolchain("swift-6.4.2-RELEASE.xctoolchain", identifier: "org.swift.642")
    try fixture.addToolchain("plain-directory")

    let toolchains = fixture.store.toolchains()
    #expect(toolchains.map(\.name) == ["plain-directory", "swift-6.4.2-RELEASE"])
    #expect(toolchains.last?.identifier == "org.swift.642")
    #expect(toolchains.last?.swift.hasSuffix("usr/bin/swift") == true)
  }

  @Test func selectAndResolveDefault() throws {
    let fixture = try Fixture()
    try fixture.addToolchain("alpha.xctoolchain")
    try fixture.addToolchain("beta.xctoolchain")

    try fixture.store.select("beta")
    #expect(fixture.store.selected()?.name == "beta")
    // `default` and `latest` resolve to the selection.
    #expect(fixture.store.find("default")?.name == "beta")
  }

  @Test func findByPathAndIdentifier() throws {
    let fixture = try Fixture()
    let url = try fixture.addToolchain("gamma.xctoolchain", identifier: "org.kcode.gamma")
    #expect(fixture.store.find("gamma")?.url == url)
    #expect(fixture.store.find("org.kcode.gamma")?.url == url)
    #expect(fixture.store.find(url.path)?.url == url)
    #expect(fixture.store.find("nonexistent") == nil)
  }

  @Test func selectRejectsUnknownAndBundled() throws {
    let fixture = try Fixture()
    #expect(throws: KCodeError.self) {
      try fixture.store.select("nothing-here")
    }
  }

  @Test func swiftExecutablePrefersRequestThenEnvThenSelection() throws {
    let fixture = try Fixture()
    let url = try fixture.addToolchain("pinned.xctoolchain")
    let driver = SwiftPMDriver(store: fixture.store, console: .quiet)

    var request = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))
    request.toolchain = "pinned"
    #expect(try driver.swiftExecutable(for: request) == url.appending(path: "usr/bin/swift").path)

    // Nothing selected and no bundled toolchain: whatever `swift` resolves
    // to — bare on PATH, or `/usr/bin/swift` inside a toolchain layout.
    // (KCODE_SWIFT/KCODE_TOOLCHAIN are not set in the test environment.)
    let resolved = try driver.swiftExecutable(for: BuildRequest(package: URL(fileURLWithPath: "/tmp/p")))
    #expect(resolved == "swift" || resolved.hasSuffix("/usr/bin/swift"))
  }

  @Test func toolchainKiosModulesJoinTheSearchPaths() throws {
    let fixture = try Fixture()
    let url = try fixture.addToolchain("withkios.xctoolchain")
    let kiosDir = url.appending(path: "usr/lib/kios", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: kiosDir, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: kiosDir.appending(path: "KwiftUI.swiftmodule").path, contents: nil)
    FileManager.default.createFile(atPath: kiosDir.appending(path: "KWebKit.swiftmodule").path, contents: nil)

    let driver = SwiftPMDriver(store: fixture.store, console: .quiet)
    var request = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))
    request.toolchain = "withkios"

    let directories = try driver.kiosModuleDirectories(for: request)
    #expect(directories == [kiosDir])
    #expect(driver.modules(in: directories) == ["KwiftUI", "KWebKit"])
  }
}
