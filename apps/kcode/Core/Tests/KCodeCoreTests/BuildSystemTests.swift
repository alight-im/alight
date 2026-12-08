import Foundation
import Testing
@testable import KCodeCore

@Suite("Build system selection")
struct BuildSystemTests {
  @Test func parsesSwiftPMSpellings() throws {
    #expect(try BuildSystem(argument: "native") == .native)
    #expect(try BuildSystem(argument: "swiftbuild") == .swiftbuild)
    #expect(try BuildSystem(argument: "xcode") == .xcode)
    #expect(throws: KCodeError.self) {
      try BuildSystem(argument: "make")
    }
  }

  @Test func buildTestAndRunCarryTheSelectedBuildSystem() throws {
    var request = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))
    request.buildSystem = .native
    let driver = SwiftPMDriver(console: .quiet)

    for command in [
      try driver.buildCommand(for: request),
      try driver.testCommand(for: request),
      try driver.runCommand(for: request),
    ] {
      guard let option = command.arguments.firstIndex(of: "--build-system") else {
        Issue.record("missing --build-system in \(command.arguments)")
        continue
      }
      #expect(command.arguments.indices.contains(option + 1))
      #expect(command.arguments[option + 1] == "native")
    }
  }

  @Test func defaultBuildSystemAddsNoFlag() throws {
    let request = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))
    let command = try SwiftPMDriver(console: .quiet).buildCommand(for: request)
    #expect(!command.arguments.contains("--build-system"))
  }

  @Test func disabledIndexStoreReachesBuildTestAndRun() throws {
    var request = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))
    request.indexStoreDisabled = true
    let driver = SwiftPMDriver(console: .quiet)

    for command in [
      try driver.buildCommand(for: request),
      try driver.testCommand(for: request),
      try driver.runCommand(for: request),
    ] {
      #expect(command.arguments.contains("--disable-index-store"))
    }

    var indexed = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))
    indexed.indexStoreDisabled = false
    let indexedCommand = try driver.buildCommand(for: indexed)
    #expect(!indexedCommand.arguments.contains("--disable-index-store"))
  }

  @Test func swiftSDKReachesBuildTestAndRun() throws {
    var request = BuildRequest(package: URL(fileURLWithPath: NSTemporaryDirectory()))
    request.swiftSDK = "aarch64-swift-linux-musl"
    let driver = SwiftPMDriver(console: .quiet)
    for command in [try driver.buildCommand(for: request), try driver.testCommand(for: request),
                    try driver.runCommand(for: request)] {
      let option = try #require(command.arguments.firstIndex(of: "--swift-sdk"))
      #expect(command.arguments[option + 1] == request.swiftSDK)
    }
  }

}
