import CairnAPIExternalFramework

extension Cli {
  /// Formats the approved request's state as observed by the server, including when
  /// its landing completed separately from the outcomes returned by this call.
  package static func approvalReport(_ response: JSONValue) throws -> String {
    guard let request = response["changeset"], let id = request["id"]?.unsignedInteger,
          let state = request["state"]?.string, let label = request["stateLabel"]?.string,
          let coverage = response["coverage"], let covered = coverage["covered"]?.unsignedInteger,
          let paths = coverage["paths"]?.array, let outcomes = response["landed"]?.array else {
      throw ClientError("incomplete changeset approval response")
    }

    var detail = label
    if state == "landed", let sequence = request["landedAs"]?.unsignedInteger {
      detail += " as sequence \(sequence)"
      if let landing = outcomes.first(where: { $0["changeset"]?.unsignedInteger == id })?["landing"]?.string {
        detail += " (\(landing))"
      }
    } else if state == "conflicted", let task = request["task"]?.unsignedInteger {
      detail += " (conflict task #\(task))"
    }
    var lines = ["approved #\(id): \(covered) of \(paths.count) files covered", "  #\(id) \(detail)"]
    for outcome in outcomes where outcome["changeset"]?.unsignedInteger != id {
      guard let other = outcome["changeset"]?.unsignedInteger, let result = outcome["result"]?.string else {
        throw ClientError("incomplete landing outcome")
      }
      var line = "  #\(other) \(result)"
      if let sequence = outcome["sequence"]?.unsignedInteger {
        line += " as sequence \(sequence)"
        if let landing = outcome["landing"]?.string { line += " (\(landing))" }
      }
      if let task = outcome["task"]?.unsignedInteger { line += " (conflict task #\(task))" }
      lines.append(line)
    }
    return lines.joined(separator: "\n")
  }
}
