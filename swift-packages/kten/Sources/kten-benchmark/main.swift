import Foundation
import Kten

/// Kten's encode and decode at growing document sizes: a long array of
/// records, as a volume's file index or snapshot manifest holds, and an
/// object with as many members. Time per member must stay flat as the
/// document grows.
///
///     swift run -c release kten-benchmark [members ...]
///
/// Prints one row per size: members, encoded MiB, encode and decode wall
/// time, and decode time per member.

struct Entry: Codable {
  var path: String
  var size: Int
  var modified: Double
  var chunks: [String]
}

struct Index: Codable {
  var entries: [Entry]
  var byPath: [String: Entry]
}

let sizes = CommandLine.arguments.dropFirst().compactMap(Int.init)
let clock = ContinuousClock()
func seconds(_ duration: Duration) -> Double {
  Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
}

print("| members | encoded MiB | encode s | decode s | decode µs per member |")
print("| --- | --- | --- | --- | --- |")
for count in sizes.isEmpty ? [10_000, 100_000, 500_000] : sizes {
  var entries: [Entry] = []
  var byPath: [String: Entry] = [:]
  entries.reserveCapacity(count)
  for index in 0 ..< count {
    let entry = Entry(path: "files/\(index % 1_000)/\(index)", size: index, modified: Double(index), chunks: ["\(index)"])
    entries.append(entry)
    byPath[entry.path] = entry
  }
  let index = Index(entries: entries, byPath: byPath)
  var started = clock.now
  let data = try KtenEncoder().encode(index)
  let encode = seconds(clock.now - started)
  started = clock.now
  let decoded = try KtenDecoder().decode(Index.self, from: data)
  let decode = seconds(clock.now - started)
  guard decoded.entries.count == count, decoded.byPath.count == count else {
    fatalError("decoded \(decoded.entries.count) entries and \(decoded.byPath.count) paths, encoded \(count)")
  }
  print(String(format: "| %d | %.1f | %.3f | %.3f | %.2f |",
               count * 2, Double(data.count) / 1_048_576, encode, decode, decode * 1e6 / Double(count * 2)))
}
