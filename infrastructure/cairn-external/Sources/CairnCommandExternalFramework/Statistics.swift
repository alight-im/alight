import CairnExternalFramework
import Foundation

/// Prints a stored snapshot or request delta; the server does the counting.
func statisticsCommand(api: ClientApi, _ arguments: Cli.Args, json: Bool) async throws {
  let query = try RepositoryStatistics(arguments: arguments)
  let result = try query.project(await query.execute(using: api))
  if json { return try printJson(result) }
  if result["status"]?.string == "indexing" {
    print("Statistics are indexing; try again when the index is ready.")
    return
  }
  let isDelta = query.request != nil
  let target = query.path.isEmpty ? query.repository : "\(query.repository)/\(query.path)"
  if let request = query.request {
    let revision = query.revision.map { ", revision \($0)" } ?? ""
    print("\(target) · request #\(request)\(revision) · base sequence \(shown(result["sequence"]))")
  } else {
    print("\(target) · sequence \(shown(result["sequence"]))")
  }
  func number(_ row: JSONValue, _ key: String) -> String {
    let value = row[key]?.integer ?? 0
    return isDelta && value > 0 ? "+\(value)" : "\(value)"
  }
  func printRows(_ rows: [JSONValue], excluded: Bool) {
    for row in rows {
      let language = row["language"]?.string ?? ""
      let origin = excluded ? " [\(row["origin"]?.string ?? "excluded")]" : ""
      print("\(language)\(origin)  \(number(row, "lines")) lines  \(number(row, "files")) files  \(number(row, "bytes")) bytes")
    }
  }
  let rows = result["languages"]?.array ?? []
  let excluded = result["excluded"]?.array ?? []
  if rows.isEmpty && excluded.isEmpty { print("No matching language statistics.") }
  printRows(rows, excluded: false)
  if !excluded.isEmpty {
    print("Excluded:")
    printRows(excluded, excluded: true)
  }
}
