@testable import TarwinMM
import Testing

/// A table is a view of the storage it was created over: what is written
/// through the table is in the storage, what is in the storage is read through
/// the table, and every copy of the table reaches the same records.
@Test func recordTableReadsAndWritesTheStorageItWasCreatedOver() {
  var storage = [UInt64](repeating: 0, count: 257)
  storage.withUnsafeMutableBufferPointer { buffer in
    let table = RecordTable(buffer)
    #expect(table.count == buffer.count)
    #expect(!table.isEmpty)
    #expect(table.indices == buffer.indices)
    for position in table.indices { table[position] = UInt64(position) &* 31 }
    let copy = table
    var agree = true
    for position in buffer.indices {
      agree = agree && buffer[position] == UInt64(position) &* 31
        && copy[position] == buffer[position]
    }
    #expect(agree)
    buffer[200] = 7
    copy[3] &+= 1
    #expect(table[200] == 7)
    #expect(table[3] == 94)
    #expect(table.baseAddress == buffer.baseAddress)
    #expect(table.buffer.count == buffer.count)
  }
}

@Test func recordTableOverNoStorageIsEmpty() {
  let table = RecordTable(UnsafeMutableBufferPointer<UInt64>(start: nil, count: 0))
  #expect(table.isEmpty)
  #expect(table.indices.isEmpty)
  #expect(table.baseAddress == nil)
}

/// A record with several fields is changed in place, field by field, and the
/// change is the record's, not a copy's.
@Test func recordTableChangesARecordInPlace() {
  struct Pair { var low = 0; var high = 0 }
  var storage = [Pair](repeating: Pair(), count: 8)
  storage.withUnsafeMutableBufferPointer { buffer in
    let table = RecordTable(buffer)
    table[5].high = 11
    table[5].low += 4
    #expect(buffer[5].low == 4 && buffer[5].high == 11)
    #expect(buffer[4].low == 0 && buffer[6].high == 0)
  }
}

@Test func recordCellReadsAndWritesTheRecordItWasCreatedOver() {
  var record = 5
  withUnsafeMutablePointer(to: &record) { pointer in
    let cell = RecordCell(pointer)
    let copy = cell
    cell.pointee += 3
    #expect(copy.pointee == 8)
    #expect(pointer.pointee == 8)
    pointer.pointee = -1
    #expect(cell.pointee == -1)
    #expect(cell.pointer == pointer)
  }
}

/// Benchmark: reaching a record costs the same in a table of a million
/// records as in one of a thousand. The same number of reads and writes is
/// timed over both, best of several rounds, and the large table may not be
/// several times slower per access.
@Test func recordTableAccessCostDoesNotGrowWithTheTable() {
  func bestRound(count: Int, accesses: Int) -> Duration {
    var storage = [UInt64](repeating: 1, count: count)
    return storage.withUnsafeMutableBufferPointer { buffer in
      let table = RecordTable(buffer)
      let clock = ContinuousClock()
      var best = Duration.seconds(3600)
      var sink: UInt64 = 0
      for _ in 0..<7 {
        let elapsed = clock.measure {
          var position = 0
          for step in 0..<accesses {
            table[position] &+= UInt64(truncatingIfNeeded: step)
            sink &+= table[position]
            position += 1
            if position == count { position = 0 }
          }
        }
        if elapsed < best { best = elapsed }
      }
      #expect(sink != 0)
      return best
    }
  }
  let accesses = 4_000_000
  let small = bestRound(count: 1 << 10, accesses: accesses)
  let large = bestRound(count: 1 << 20, accesses: accesses)
  #expect(large < small * 8 + .milliseconds(20))
}
