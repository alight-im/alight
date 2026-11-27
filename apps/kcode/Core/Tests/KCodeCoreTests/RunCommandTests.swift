import Foundation
import Testing
@testable import KCodeCore

@Suite("swift run command construction")
struct RunCommandTests {
  @Test func executableFollowsSwiftPMOptionsAndPrecedesProgramArguments() throws {
    let package = FileManager.default.temporaryDirectory
      .appending(path: "kcode-run-command-\(UUID().uuidString)", directoryHint: .isDirectory)
    var request = BuildRequest(package: package)
    request.target = "Harmony"
    request.buildSystem = .native
    request.extraSwiftFlags = ["-Xswiftc", "-DRUN_COMMAND_TEST"]

    let command = try SwiftPMDriver(console: .quiet).runCommand(
      for: request, arguments: ["--program-argument"])
    let arguments = command.arguments

    let executable = try #require(arguments.firstIndex(of: "Harmony"))
    for option in [
      "--scratch-path",
      "--disable-automatic-resolution",
      "--build-system",
      "-DRUN_COMMAND_TEST",
    ] {
      let index = try #require(arguments.firstIndex(of: option))
      #expect(index < executable)
    }
    let separator = try #require(arguments.firstIndex(of: "--"))
    #expect(executable < separator)
    #expect(arguments[separator + 1] == "--program-argument")
  }
}
