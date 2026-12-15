import ArgumentParser
import KCodeCore
import Testing

@testable import kcode

@Suite("Compiler arguments")
struct BuildOptionsTests {
  @Test func compilerValuesStaySeparateFromBuildAndProgramArguments() throws {
    let compiler = ["-driver-batch-size-limit", "8", "-D", "LOG_LAYOUT"]
    let flags = compiler.flatMap { ["--Xswiftc", $0] }
    let command = try Run.parse(flags + ["--disable-index-store", "--jobs", "2", "--", "-D"])
    let request = try command.options.request()
    #expect(request.extraSwiftFlags == compiler.flatMap { ["-Xswiftc", $0] })
    #expect(request.jobs == 2)
    #expect(request.indexStoreDisabled)
    #expect(command.programArguments == ["-D"])
  }

  @Test func forwardsLargeFlagListsInOrder() throws {
    let values = (0..<1_000).map { "-DFEATURE_\($0)" }
    let flags = values.map { "--Xswiftc=\($0)" }
    let options = try BuildOptions.parse(flags)
    let clock = ContinuousClock()
    let start = clock.now
    let request = try options.request()
    let elapsed = start.duration(to: clock.now)
    #expect(request.extraSwiftFlags == values.flatMap { ["-Xswiftc", $0] })
    print("Forwarded", values.count, "compiler arguments in", elapsed)
  }
}
