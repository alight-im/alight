import Foundation
import Testing
@testable import KCodeCore

@Suite("SwiftPM build execution")
struct SwiftPMDriverBuildExecutionTests {
  @Test func noKiosBuildSkipsManifestResolution() async throws {
    // An invalid manifest makes any unexpected dump-package query fail.
    let fixture = try Fixture(manifest: "// swift-tools-version: 6.0\n")
    defer { fixture.remove() }
    var request = fixture.request
    request.kiosAliasing = false
    let command = try await fixture.driver.preparedBuildCommand(for: request)
    #expect(command.arguments.first == "build")
    #expect(!command.arguments.contains("-enable-library-evolution"))
  }

  @Test func kiosBuildReadsFrameworkDependenciesFromSwiftPM() async throws {
    let fixture = try Fixture(manifest: """
      // swift-tools-version: 6.0
      import PackageDescription
      let package = Package(name: "Fixture", targets: [
        .target(name: "Fixture", dependencies: ["KwiftUI"]),
        .target(name: "KwiftUI"),
      ])
      """)
    defer { fixture.remove() }
    var request = fixture.request
    request.kiosAliasing = true
    let command = try await fixture.driver.preparedBuildCommand(for: request)
    #expect(command.arguments.contains("SwiftUI=KwiftUI"))
    #expect(command.arguments.contains("-enable-library-evolution"))
  }

  @Test func prebuiltFrameworksKeepClientDependenciesNonresilient() throws {
    let fixture = try Fixture(manifest: "// swift-tools-version: 6.0\n")
    defer { fixture.remove() }
    var request = fixture.request
    request.kiosAliasing = true
    let modules = KiosModuleSet(directories: [fixture.root], modules: ["KwiftUI"])
    for command in [
      try fixture.driver.buildCommand(for: request, kiosModules: modules),
      try fixture.driver.runCommand(for: request, kiosModules: modules),
      try fixture.driver.testCommand(for: request, kiosModules: modules),
    ] {
      #expect(command.arguments.contains("SwiftUI=KwiftUI"))
      #expect(command.arguments.contains("native"))
      #expect(command.environment["SWIFT_EXEC"] != nil)
      #expect(!command.arguments.contains("-enable-library-evolution"))
    }
  }

  private struct Fixture {
    let root: URL
    let driver: SwiftPMDriver
    let request: BuildRequest

    init(manifest: String) throws {
      root = FileManager.default.temporaryDirectory
        .appending(path: "kcode-build-\(UUID().uuidString)", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      try Data(manifest.utf8).write(to: root.appending(path: "Package.swift"))
      driver = SwiftPMDriver(
        store: ToolchainStore(directory: root, console: .quiet),
        sdkStore: SDKStore(directory: root, console: .quiet), console: .quiet)
      var request = BuildRequest(package: root)
      request.derivedData = root.appending(path: "Scratch", directoryHint: .isDirectory)
      self.request = request
    }

    func remove() {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
  }
}
