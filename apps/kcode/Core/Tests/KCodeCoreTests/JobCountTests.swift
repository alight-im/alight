import Foundation
import Testing
@testable import KCodeCore

@Suite("Build job count")
struct JobCountTests {
  private func packageURL() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "kcode-job-count-package", directoryHint: .isDirectory)
  }

  @Test func buildTestAndRunCarryTheSelectedJobCount() throws {
    var request = BuildRequest(package: packageURL())
    request.jobs = 1
    let driver = SwiftPMDriver(console: .quiet)

    for command in [
      try driver.buildCommand(for: request),
      try driver.testCommand(for: request),
      try driver.runCommand(for: request),
    ] {
      guard let option = command.arguments.firstIndex(of: "--jobs") else {
        Issue.record("missing --jobs in \(command.arguments)")
        continue
      }
      #expect(command.arguments.indices.contains(option + 1))
      #expect(command.arguments[option + 1] == "1")
    }
  }

  @Test func defaultJobCountAddsNoFlag() throws {
    let request = BuildRequest(package: packageURL())
    let command = try SwiftPMDriver(console: .quiet).buildCommand(for: request)
    #expect(!command.arguments.contains("--jobs"))
  }

  @Test func nonPositiveJobCountsAreRejected() throws {
    for jobs in [0, -2] {
      var request = BuildRequest(package: packageURL())
      request.jobs = jobs
      #expect(throws: KCodeError.self) {
        try SwiftPMDriver(console: .quiet).buildCommand(for: request)
      }
    }
  }

  @Test func xcodebuildJobsBecomeRequestJobs() throws {
    let parsed = try XcodebuildRequest(arguments: ["build", "-jobs", "1"])
    #expect(parsed.jobs == 1)
    #expect(parsed.settings["-jobs"] == nil)
    #expect(parsed.buildRequest(defaultPackage: packageURL()).jobs == 1)

    #expect(throws: KCodeError.self) {
      try XcodebuildRequest(arguments: ["build", "-jobs", "0"])
    }
  }
}
