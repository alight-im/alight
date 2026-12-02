import Foundation
import Testing

@testable import Acceptance

@Test func syscallCallDefinitionsMatchGeneratedTableExactly() throws {
  let generatedURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // AcceptanceTests
    .deletingLastPathComponent()  // tests
    .deletingLastPathComponent()  // conformance
    .deletingLastPathComponent()  // tarwin
    .appendingPathComponent("tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift")
  let generated = try String(contentsOf: generatedURL, encoding: .utf8)
  var expected: [SyscallCallDefinition] = []
  for line in generated.components(separatedBy: .newlines) {
    guard line.hasPrefix("    public static let ") else { continue }
    let assignment = line.dropFirst("    public static let ".count)
    guard let separator = assignment.range(of: ": UInt64 = "),
      let number = UInt64(assignment[separator.upperBound...])
    else { continue }
    expected.append(
      SyscallCallDefinition(symbol: String(assignment[..<separator.lowerBound]), number: number))
  }
  #expect(!expected.isEmpty)
  #expect(syscallCallDefinitions == expected)
  #expect(Set(syscallCallDefinitions.map(\.symbol)).count == syscallCallDefinitions.count)
  #expect(Set(syscallCallDefinitions.map(\.number)).count == syscallCallDefinitions.count)
}

@Test func acceptanceDefinitionsEnumerateEverySyscallForValidAndInvalidArguments() throws {
  let ref = try #require(qemuSuiteReference("qemu-suite\taarch64\tvirt\ttrain\tyes\tno"))
  let text = requiredDefinitions(ref, run: UUID())
  let rows = text.components(separatedBy: .newlines).filter { $0.hasPrefix("syscall\t") }
  #expect(rows.count == syscallCallDefinitions.count)
  for call in [syscallCallDefinitions.first, syscallCallDefinitions.last].compactMap({ $0 }) {
    #expect(
      rows.contains(
        ["syscall", String(call.number), call.symbol, "valid-and-invalid-arguments"]
          .joined(separator: "\t")))
  }
  #expect(rows.contains("syscall\t65805\tmmioRangeMap\tvalid-and-invalid-arguments"))
}
