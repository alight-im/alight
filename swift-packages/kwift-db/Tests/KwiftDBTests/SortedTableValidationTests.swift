import Foundation
@testable import KwiftDB
import Testing

/// Table validation reads blocks as a stream and checks the ordering across
/// their boundaries as well as inside each block.
@Suite("Sorted table validation")
struct SortedTableValidationTests {
  @Test("validation rejects entries disordered across a block boundary")
  func rejectsBoundaryDisorder() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "table-validation-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let url = root.appending(path: "91.table")
    let record = try writeTableWithDisorderedBoundary(at: url)
    let table = try SortedTable.open(record: record, at: url)

    #expect(throws: KwiftDBError.self) { try table.validateBlocks(cache: KeptBlocks()) }
    try table.close()
  }

  /// Writes a physically checksummed `KIRADB01` table whose index opens, but
  /// whose second data block begins before the first block's last key. A
  /// writer never emits this layout; it is what a torn or corrupted data
  /// section can leave behind while every block checksum still passes.
  private func writeTableWithDisorderedBoundary(at url: URL) throws -> TableRecord {
    func entry(_ key: String) -> Entry {
      Entry(key: Array(key.utf8), sequence: DatabaseUInt(1), version: .put(Array("value".utf8)))
    }
    func block(_ entries: [Entry]) -> Data {
      var block = Data()
      for item in entries { TableCodec.append(item, to: &block) }
      return block
    }
    func checked(_ block: Data) -> Data {
      var stored = block
      CRC32C.append(CRC32C.checksum(block), to: &stored)
      return stored
    }

    let firstBlock = block([entry("b"), entry("c")])
    let secondBlock = block([entry("a")])
    var file = Data()
    let firstOffset = UInt64(file.count)
    file.append(checked(firstBlock))
    let secondOffset = UInt64(file.count)
    file.append(checked(secondBlock))

    let filterBlock = try BloomFilter.build(keys: [Array("a".utf8), Array("b".utf8), Array("c".utf8)]).encode()
    let filterOffset = UInt64(file.count)
    file.append(checked(filterBlock))

    let indexOffset = UInt64(file.count)
    var indexBlock = Data()
    TableCodec.append(BlockHandle(lastKey: Array("c".utf8), offset: firstOffset, length: firstBlock.count), to: &indexBlock)
    TableCodec.append(BlockHandle(lastKey: Array("z".utf8), offset: secondOffset, length: secondBlock.count), to: &indexBlock)
    file.append(checked(indexBlock))

    var footer = Data()
    for value in [filterOffset, UInt64(filterBlock.count), indexOffset, UInt64(indexBlock.count)] {
      BinaryWriter.appendBigEndian(UInt32(value), to: &footer)
    }
    footer.append(contentsOf: TableCodec.magicV1)
    file.append(footer)
    try file.write(to: url)

    return TableRecord(
      level: 0,
      number: DatabaseUInt(91),
      smallest: Array("a".utf8),
      largest: Array("z".utf8)
    )
  }
}
