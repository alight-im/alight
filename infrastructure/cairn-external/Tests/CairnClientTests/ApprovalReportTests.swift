import CairnAPIExternalFramework
import CairnExternalFramework
import Testing

@Suite struct ApprovalReportTests {
  private func report(_ changeset: [String: JSONValue], outcomes: [JSONValue] = []) throws -> String {
    var request = changeset
    request["id"] = .number(7)
    return try Cli.approvalReport(.object([
      "changeset": .object(request),
      "coverage": .object(["covered": .number(1), "paths": .array([.object([:])])]),
      "landed": .array(outcomes),
    ]))
  }

  @Test(arguments: [
    ("review", "in review"), ("queued", "queued"),
    ("queued", "waiting on #2 (in review)"), ("queued", "blocked by #2 (conflicted)"),
  ])
  func reportsServerStateWithoutLandingEvents(state: String, label: String) throws {
    let output = try report(["state": .string(state), "stateLabel": .string(label)])
    #expect(output.contains(label))
  }

  @Test func reportsConflictTaskWhenAnotherRequestLanded() throws {
    let output = try report([
      "state": .string("conflicted"), "stateLabel": .string("conflicted"), "task": .number(83),
    ], outcomes: [.object(["changeset": .number(9), "result": .string("landed"), "sequence": .number(56)])])
    let lines = output.split(separator: "\n")
    #expect(lines.contains { $0.contains("#7") && $0.contains("conflicted") && $0.contains("83") })
    #expect(lines.contains { $0.contains("#9") && $0.contains("landed") && $0.contains("56") })
  }

  @Test func reportsSequenceWhenLandingCompletedOutsideTheCall() throws {
    let output = try report(["state": .string("landed"), "stateLabel": .string("landed"), "landedAs": .number(41)])
    #expect(output.split(separator: "\n").contains { $0.contains("#7") && $0.contains("41") })
  }
}
