import ArgumentParser
import Testing

@testable import kcode

@Suite("kcode run argument parsing")
struct RunCommandParsingTests {
  @Test func programArgumentsAfterTheTerminatorDoNotIncludeTheTerminator() throws {
    let command = try Run.parse(["--scheme", "Harmony", "--", "--program-argument", "value"])

    #expect(command.programArguments == ["--program-argument", "value"])
    #expect(command.options.scheme == "Harmony")
  }

  @Test func ordinaryProgramArgumentsRemainForwardable() throws {
    let command = try Run.parse(["--scheme", "Harmony", "first", "second"])

    #expect(command.programArguments == ["first", "second"])
    #expect(command.options.scheme == "Harmony")
  }
}
