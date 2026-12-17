@testable import KwiftDB
import Foundation
import Testing

/// The memory table keeps its entries in runs; it must answer exactly as one
/// sorted array of every version would, and a copy taken before a write (a
/// read snapshot's) must not see the write.
@Suite("Memory table")
struct MemoryTableTests {
  /// Every version written, newest first per key: the reference.
  private struct Reference {
    var versions: [(key: [UInt8], sequence: Int, value: [UInt8]?)] = []

    func find(_ key: [UInt8], at snapshot: Int) -> [UInt8]?? {
      for version in versions.reversed() where version.key == key && version.sequence <= snapshot {
        return .some(version.value)
      }
      return nil
    }
  }

  private static func key(_ number: Int) -> [UInt8] { Array("key-\(number)".utf8) }

  @Test("answers as one sorted array of every version would, batch by batch")
  func answersLikeASortedArray() throws {
    var generator = SystemRandomNumberGenerator()
    var table = MemoryTable()
    var reference = Reference()
    var copies: [(table: MemoryTable, reference: Reference, sequence: Int)] = []
    for sequence in 1...3_000 {
      // Mostly single writes, some small batches, a few larger than a run,
      // with repeated keys inside a batch (the later operation wins).
      let size = sequence % 500 == 0 ? 1_500 : (sequence % 7 == 0 ? Int.random(in: 2...20, using: &generator) : 1)
      var operations: [WriteOperation] = []
      for _ in 0..<size {
        let key = Self.key(Int.random(in: 0..<2_000, using: &generator))
        if Int.random(in: 0..<5, using: &generator) == 0 {
          operations.append(.delete(key: key))
        } else {
          operations.append(.put(key: key, value: Array("v\(sequence)-\(operations.count)".utf8)))
        }
      }
      table.insert(SequencedBatch(sequence: try DatabaseUInt("\(sequence)"), operations: operations))
      for operation in operations {
        switch operation {
        case .put(let key, let value): reference.versions.append((key, sequence, value))
        case .delete(let key): reference.versions.append((key, sequence, nil))
        }
      }
      if sequence % 400 == 0 { copies.append((table, reference, sequence)) }
    }

    func check(_ table: MemoryTable, _ reference: Reference, upTo last: Int) throws {
      for probe in 0..<2_050 {
        let key = Self.key(probe)
        for snapshot in [last / 3, last] {
          let expected = reference.find(key, at: snapshot)
          let found = table.find(key, at: try DatabaseUInt("\(snapshot)"))
          switch (expected, found) {
          case (nil, nil): break
          case (.some(let value?), .put(let bytes)?): #expect(value == bytes, "key \(probe) at \(snapshot)")
          case (.some(nil), .delete?): break
          default: Issue.record("key \(probe) at \(snapshot): expected \(String(describing: expected)), found \(String(describing: found))")
          }
        }
      }
      // A range answers every visible version in key order, newest first.
      let entries = table.entries(from: Self.key(100), to: Self.key(200), at: try DatabaseUInt("\(last)"))
      for (earlier, later) in zip(entries, entries.dropFirst()) {
        #expect(!later.precedes(key: earlier.key, sequence: earlier.sequence))
      }
      let inRange = reference.versions.filter {
        KeyOrder.compare($0.key, Self.key(100)) >= 0 && KeyOrder.compare($0.key, Self.key(200)) < 0
      }
      #expect(entries.count == inRange.count)
      #expect(table.entries.count == reference.versions.count)
      // A cursor reads the same versions one at a time, at either snapshot
      // and with an open end.
      for snapshot in [last / 3, last] {
        let sequence = try DatabaseUInt("\(snapshot)")
        let ranges: [(start: [UInt8], end: [UInt8]?)] = [(Self.key(100), Self.key(200)), (Self.key(1_900), nil)]
        for (start, end) in ranges {
          var cursor = table.cursor(from: start, below: end, at: sequence)
          var read: [Entry] = []
          while let entry = cursor.next() { read.append(entry) }
          #expect(read == table.entries(from: start, below: end, at: sequence))
        }
      }
    }

    try check(table, reference, upTo: 3_000)
    // Each earlier copy still answers as of when it was taken.
    for copy in copies { try check(copy.table, copy.reference, upTo: copy.sequence) }
  }
}

/// A batch made from operations already merged per key answers as one built
/// key by key.
@Suite("Write batch")
struct WriteBatchDistinctTests {
  @Test("a batch of distinct operations equals one built key by key")
  func distinctBatchesMatch() {
    var operations: [WriteOperation] = []
    for index in 0..<50 {
      let key: [UInt8] = [UInt8(index)]
      if index % 3 == 0 {
        operations.append(.delete(key: key))
      } else {
        operations.append(.put(key: key, value: [UInt8(index), 1]))
      }
    }
    var built = WriteBatch()
    for operation in operations {
      switch operation {
      case .put(let key, let value): built.put(value, for: key)
      case .delete(let key): built.delete(key)
      }
    }
    var distinct = WriteBatch(distinct: operations)
    #expect(distinct == built)
    #expect(distinct.operation(for: [4]) == .put(key: [4], value: [4, 1]))
    // Adding to it afterwards still replaces by key.
    distinct.put([9], for: [4])
    built.put([9], for: [4])
    #expect(distinct == built)
    #expect(distinct.operations.count == 50)
  }
}
