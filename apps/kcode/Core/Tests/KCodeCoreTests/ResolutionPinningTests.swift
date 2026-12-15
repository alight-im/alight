import Foundation
import Testing
@testable import KCodeCore

@Suite("Dependency resolution pinning")
struct ResolutionPinningTests {
  @Test func buildTestAndRunDoNotResolveDependenciesImplicitly() throws {
    let package = FileManager.default.temporaryDirectory
      .appending(path: "kcode-resolution-pinning-\(UUID().uuidString)", directoryHint: .isDirectory)
    let request = BuildRequest(package: package)
    let driver = SwiftPMDriver(console: .quiet)

    for command in try [
      driver.buildCommand(for: request),
      driver.testCommand(for: request),
      driver.runCommand(for: request),
    ] {
      #expect(command.arguments.contains("--disable-automatic-resolution"))
    }
  }

  @Test func pipelineOwnedPackagesCanOptIntoImplicitResolution() throws {
    let package = FileManager.default.temporaryDirectory
      .appending(path: "kcode-resolution-opt-in-\(UUID().uuidString)", directoryHint: .isDirectory)
    var request = BuildRequest(package: package)
    request.automaticallyResolveDependencies = true

    let command = try SwiftPMDriver(console: .quiet).buildCommand(for: request)
    #expect(!command.arguments.contains("--disable-automatic-resolution"))
  }

  @Test func readsDependenciesInTheRequestedPackage() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try """
    // swift-tools-version: 6.0
    import PackageDescription
    let package = Package(name: "DependencyQuery")
    """.write(to: root.appending(path: "Package.swift"), atomically: true, encoding: .utf8)
    var request = BuildRequest(package: root)
    request.derivedData = root.appending(path: "products")
    let command = try SwiftPMDriver(console: .quiet).packageCommand(
      ["--disable-automatic-resolution", "show-dependencies", "--format", "flatlist"], for: request)
    let status = try await ProcessRunner.run(command)
    #expect(status == 0)
    #expect(FileManager.default.fileExists(atPath: root.appending(path: "products").path))
  }

  @Test func explicitDependencyCommandsRemainAbleToResolve() throws {
    let package = FileManager.default.temporaryDirectory
      .appending(path: "kcode-resolution-explicit-\(UUID().uuidString)", directoryHint: .isDirectory)
    let request = BuildRequest(package: package)
    let driver = SwiftPMDriver(console: .quiet)

    let resolve = try driver.packageCommand(["resolve"], for: request)
    let update = try driver.packageCommand(["update"], for: request)
    #expect(!resolve.arguments.contains("--disable-automatic-resolution"))
    #expect(!update.arguments.contains("--disable-automatic-resolution"))
  }
}
