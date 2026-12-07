import Foundation
@testable import KwiftDB
import Testing

#if canImport(Darwin)
  import Darwin
#endif

/// Entries of a block of small records: keys sharing prefixes, short values,
/// deletions, several versions of one key.
private func blockEntries(_ block: Int, count: Int = 300) -> [Entry] {
  (0..<count).flatMap { index -> [Entry] in
    let key = Array("records/\(block)/key-\(String(format: "%06d", index))".utf8)
    if index % 10 == 0 {
      return [
        Entry(key: key, sequence: DatabaseUInt(UInt64(900 + index)), version: .delete),
        Entry(key: key, sequence: DatabaseUInt(UInt64(index)), version: .put(Array(repeating: 7, count: 60))),
      ]
    }
    return [Entry(key: key, sequence: DatabaseUInt(UInt64(index)), version: .put(Array(repeating: UInt8(index % 251), count: 60)))]
  }
}

/// A packed block answers exactly what its entries would, and costs about
/// its bytes.
@Suite("Packed block")
struct PackedBlockTests {
  @Test("a packed block gives back its entries and finds keys in place")
  func aPackedBlockGivesBackItsEntries() throws {
    let entries = blockEntries(3) + [
      Entry(key: Array(repeating: 0xff, count: 3), sequence: try DatabaseUInt("123456789012345678901234567890"), version: .delete),
    ]
    let packed = PackedBlock(entries)
    #expect(packed.entries() == entries)
    #expect(PackedBlock([]).entries().isEmpty)
    // Unpacked, a block answers the same.
    let unpacked = PackedBlock(unpacked: entries)
    for (index, entry) in entries.enumerated() {
      #expect(unpacked.entry(at: index) == entry)
      #expect(unpacked.firstIndex(atLeast: entry.key) == packed.firstIndex(atLeast: entry.key))
    }
    // What the cache counts is the entries' own bytes and a fixed few per
    // entry, nothing per array (beyond the allocator rounding a buffer up).
    let payload = entries.reduce(0) { $0 + $1.key.count + $1.sequence.digits.count + $1.version.valueByteCount }
    let laidOut = 64 + payload + 17 * entries.count
    #expect(packed.heldBytes <= laidOut + laidOut / 8 + 1_024)
    for (index, entry) in entries.enumerated() {
      #expect(packed.sequence(at: index) == entry.sequence)
      #expect(packed.compareKey(at: index, with: entry.key) == 0)
      let expected = entries.firstIndex { !KeyOrder.precedes($0.key, entry.key) }
      #expect(packed.firstIndex(atLeast: entry.key) == expected)
    }
    #expect(packed.firstIndex(atLeast: Array("records/3/key-0000055".utf8)) == entries.firstIndex { $0.key == Array("records/3/key-000006".utf8) })
    #expect(packed.firstIndex(atLeast: [0xff, 0xff, 0xff, 0xff]) == entries.count)
    #expect(packed.firstIndex(atLeast: []) == 0)
  }

  #if canImport(Darwin)
    /// What 500 kept blocks really take on the heap (each allocation's
    /// `malloc_size`), packed against as entry arrays, beside what the
    /// cache counts for them.
    @Test("packed blocks cost about what the cache counts")
    func packedBlocksCostAboutWhatTheCacheCounts() {
      func heap<Element>(_ array: [Element]) -> (bytes: Int, allocations: Int) {
        guard array.capacity > 0 else { return (0, 0) }
        return array.withUnsafeBufferPointer { buffer in
          // The array's storage object starts 32 bytes before its elements.
          (malloc_size(UnsafeRawPointer(buffer.baseAddress!) - 32), 1)
        }
      }
      let source = (0..<500).map { blockEntries($0) }
      var plain = (bytes: 0, allocations: 0)
      for block in source {
        let decoded = block.map {
          Entry(key: $0.key.map { $0 }, sequence: DatabaseUInt(keptDigits: $0.sequence.digits.map { $0 }), version: $0.version.copied)
        }
        for part in [heap(decoded)] + decoded.flatMap({ entry -> [(bytes: Int, allocations: Int)] in
          var parts = [heap(entry.key), heap(entry.sequence.digits)]
          if case .put(let value) = entry.version { parts.append(heap(value)) }
          return parts
        }) {
          plain.bytes += part.bytes
          plain.allocations += part.allocations
        }
      }
      var packed = (bytes: 0, allocations: 0)
      var counted = 0
      for block in source.map { PackedBlock($0) } {
        for part in [heap(block.bytes), heap(block.offsets)] {
          packed.bytes += part.bytes
          packed.allocations += part.allocations
        }
        counted += block.heldBytes
      }
      print("500 blocks of ~330 entries: as entries \(plain.bytes >> 10) KiB in \(plain.allocations) allocations, packed \(packed.bytes >> 10) KiB in \(packed.allocations) allocations, counted \(counted >> 10) KiB")
      #expect(packed.allocations == 2 * 500)
      #expect(packed.bytes < plain.bytes / 2)
      #expect(packed.bytes <= counted)
    }
  #endif
}

extension Version {
  /// The same version in fresh arrays.
  fileprivate var copied: Version {
    switch self {
    case .put(let value): .put(value.map { $0 })
    case .delete: .delete
    }
  }
}
