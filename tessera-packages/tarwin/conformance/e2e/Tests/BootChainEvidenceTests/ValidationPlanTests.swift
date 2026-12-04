import Foundation
import Testing

/// Behavioral tests of the section 6 validation matrix's dry-run plan. The
/// plan is what the runner executes, so its filtering and row shape are part
/// of the harness contract; no QEMU machine is started here.
@Suite struct ValidationPlanTests {
  private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

  private func run(arguments: [String]) throws -> (status: Int32, output: String, error: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [
      "bash", packageRoot.appendingPathComponent("validate-section6.sh").path,
      FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path,
    ] + arguments
    let output = Pipe()
    let error = Pipe()
    process.standardOutput = output
    process.standardError = error
    try process.run()
    process.waitUntilExit()
    return (
      process.terminationStatus,
      String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
      String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    )
  }

  private func rows(_ output: String) -> [[String]] {
    output.split(separator: "\n", omittingEmptySubsequences: true).map {
      $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    }
  }

  @Test func thePlanIsFilteredToSelectedArchitecturesAndWellFormed() throws {
    let result = try run(arguments: ["--print-plan", "aarch64", "rv64"])
    #expect(result.status == 0)
    let rows = rows(result.output)
    #expect(!rows.isEmpty)
    var keys = Set<String>()
    for row in rows {
      #expect(row.count == 5)
      #expect(row[2] == "aarch64" || row[2] == "rv64")
      #expect(row[3] == "run" || row[3] == "boundary")
      #expect(!row[4].isEmpty)
      #expect(row[4].rangeOfCharacter(from: CharacterSet(charactersIn: "\t\r\n")) == nil)
      #expect(keys.insert(row.prefix(3).joined(separator: "\t")).inserted)
    }
  }

  @Test func onlySelectsWholeAreas() throws {
    let result = try run(arguments: ["--print-plan", "--only=handoff", "x64"])
    #expect(result.status == 0)
    let rows = rows(result.output)
    #expect(!rows.isEmpty)
    #expect(rows.allSatisfy { $0[0] == "handoff" && $0[2] == "x64" })
  }

  @Test func anEmptyOrUnknownSelectionIsRefusedBeforeMachinesStart() throws {
    let unknown = try run(arguments: ["--print-plan", "--only=unknown"])
    #expect(unknown.status != 0)
    #expect(!unknown.error.isEmpty)

    let empty = try run(arguments: ["--print-plan", "--only="])
    #expect(empty.status != 0)
    #expect(!empty.error.isEmpty)
  }
}
