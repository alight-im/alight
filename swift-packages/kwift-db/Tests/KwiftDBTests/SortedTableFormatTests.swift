import Foundation
@testable import KwiftDB
import Testing

/// `KIRADB02` tables read back every version and shrink real workloads, while
/// `KIRADB01` tables still open so existing databases keep working.
@Suite("Sorted table formats")
struct SortedTableFormatTests {
  /// A document-shaped key: shared keyspace prefix, collection, then an id.
  private func key(_ collection: Int, _ id: Int) -> [UInt8] {
    Array("docs/\(collection)/records/\(String(format: "%08d", id))".utf8)
  }

  /// A JSON-shaped value that compresses like a stored document.
  private func value(_ id: Int) -> [UInt8] {
    Array("""
      {"id": \(id), "name": "item \(id)", "price": \(id).25, "stock": \(id % 97), "tags": ["a", "b"], "note": "the same note text repeats across rows"}
      """.utf8)
  }

  private func entries(count: Int, collections: Int = 4) -> [Entry] {
    (0..<count).map { index in
      Entry(key: key(index % collections, index), sequence: DatabaseUInt(UInt64(count - index)), version: .put(value(index)))
    }
    .sorted { $0.precedes(key: $1.key, sequence: $1.sequence) }
  }

  private func write(_ entries: [Entry], format: TableCodec.Format, to directory: URL, number: UInt64 = 1) throws -> SortedTable {
    let url = directory.appending(path: "\(number).table")
    let artifact = try SortedTable.write(entries: entries, level: 0, number: DatabaseUInt(number), at: url, format: format)
    return try SortedTable.open(record: artifact.record, at: url)
  }

  private func directory(_ name: String) throws -> URL {
    let root = FileManager.default.temporaryDirectory.appending(path: "table-format-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  @Test("a KIRADB02 table returns every written version")
  func roundTrip() throws {
    let root = try directory("roundtrip")
    defer { try? FileManager.default.removeItem(at: root) }
    let written = entries(count: 2_000)
    let table = try write(written, format: .v2, to: root)
    var cache = KeptBlocks()
    #expect(try table.allEntries(cache: &cache) == written)
    for entry in [written.first!, written[1_000], written.last!] {
      #expect(try table.find(entry.key, at: DatabaseUInt(UInt64.max), cache: &cache) == entry.version)
    }
    #expect(try table.find(Array("docs/9/records/99999999".utf8), at: DatabaseUInt(UInt64.max), cache: &cache) == nil)
    try table.close()
  }

  @Test("a KIRADB01 table still opens and reads")
  func readsV1() throws {
    let root = try directory("v1")
    defer { try? FileManager.default.removeItem(at: root) }
    let written = entries(count: 500)
    let table = try write(written, format: .v1, to: root)
    var cache = KeptBlocks()
    #expect(try table.allEntries(cache: &cache) == written)
    #expect(try table.find(written[100].key, at: DatabaseUInt(UInt64.max), cache: &cache) == written[100].version)
    try table.close()
  }

  @Test("KIRADB02 stores a repetitive table in a fraction of the KIRADB01 size")
  func shrinks() throws {
    let root = try directory("shrink")
    defer { try? FileManager.default.removeItem(at: root) }
    let written = entries(count: 4_000)
    let v1 = try write(written, format: .v1, to: root, number: 1)
    let v2 = try write(written, format: .v2, to: root, number: 2)
    print("table bytes: KIRADB01 \(v1.size), KIRADB02 \(v2.size)")
    #expect(v2.size < v1.size / 3)
    try v1.close()
    try v2.close()
  }

  @Test("versions of one key spanning a block boundary stay in order")
  func keySpanningBlocks() throws {
    let root = try directory("spanning")
    defer { try? FileManager.default.removeItem(at: root) }
    // One key's many versions cross a block boundary.
    let shared = Array("shared/key".utf8)
    var written = entries(count: 300)
    for sequence in stride(from: 1_000, through: 500, by: -1) {
      written.append(Entry(key: shared, sequence: DatabaseUInt(UInt64(sequence)), version: .put(value(sequence))))
    }
    written.sort { $0.precedes(key: $1.key, sequence: $1.sequence) }
    let table = try write(written, format: .v2, to: root)
    var cache = KeptBlocks()
    #expect(try table.allEntries(cache: &cache) == written)
    #expect(try table.find(shared, at: DatabaseUInt(UInt64.max), cache: &cache) == .put(value(1_000)))
    #expect(try table.find(shared, at: DatabaseUInt(700), cache: &cache) == .put(value(700)))
    try table.close()
  }

  @Test("a store round-trips writes through flushed KIRADB02 tables")
  func store() async throws {
    let root = try directory("store")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try Store(directory: root)
    // Enough bytes to freeze and flush the memory table into sorted tables.
    let bulk = [UInt8](repeating: 42, count: 2_000)
    for batch in 0..<50 {
      var writes = WriteBatch()
      for row in 0..<50 {
        writes.put(value(row) + bulk, for: key(batch % 4, batch * 50 + row))
      }
      try await store.write(writes)
    }
    try await store.close()
    let reopened = try Store(directory: root)
    #expect(try await reopened.get(key(0, 1_234)) != nil)
    #expect(try await reopened.scan(from: Array("docs/".utf8), to: Array("docs/".utf8) + [0xff]).count == 2_500)
    try await reopened.close()
  }
}
