import Foundation
import Testing

@Test func bootDecisionIdentifiersAreUnique() {
  var url = URL(fileURLWithPath: #filePath)
  for _ in 0..<4 { url.deleteLastPathComponent() }
  url.appendPathComponent("docs/decisions.md")
  guard let text = try? String(contentsOf: url, encoding: .utf8) else {
    Issue.record("boot decision log is unreadable")
    return
  }
  var seen = Set<String>()
  var duplicates = Set<String>()
  for line in text.split(separator: "\n") {
    guard line.hasPrefix("| BO-"), line.count > 7 else { continue }
    let id = String(line.dropFirst(2).prefix(6))
    guard id.count == 6, id.hasPrefix("BO-") else { continue }
    if !seen.insert(id).inserted { duplicates.insert(id) }
  }
  #expect(duplicates.isEmpty)
}
