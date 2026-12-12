import XCTest

@testable import TarwinNetIPv6

/// Stream identity demultiplexing in the fixed-memory flow table: keyed
/// insertion, stale-id invalidation across slot reuse, backward-shift
/// deletion and slot-preserving moves.
final class FlowTableTests: XCTestCase {
  private final class Storage {
    let words: UnsafeMutableBufferPointer<UInt64>
    init(capacity: Int) {
      words = .allocate(capacity: FlowTable.storageWords(capacity: capacity)!)
    }
    deinit { words.deallocate() }
  }

  private let key: (UInt64, UInt64) = (0x1111_2222_3333_4444, 0x5555_6666_7777_8888)

  private func format(_ storage: Storage, capacity: Int) -> FlowTable {
    FlowTable(formatting: storage.words, capacity: capacity, key: key)!
  }

  private func flow(_ low: UInt64, port: UInt16 = 80) -> TcpFlow {
    TcpFlow(
      local: NetAddress(v6High: 0x2001_0db8_0000_0000, low: 1),
      remote: NetAddress(v6High: 0x2001_0db8_0000_0000, low: low),
      localPort: 443, remotePort: port)
  }

  func testInsertFindRemoveRoundTrip() {
    let storage = Storage(capacity: 4)
    let table = format(storage, capacity: 4)
    let f = flow(2)
    guard let id = table.insert(f) else { return XCTFail("an empty table admits a stream") }
    XCTAssertEqual(table.count, 1)
    XCTAssertEqual(table.find(f), id)
    XCTAssertEqual(table.flow(of: id), f)
    XCTAssertNotNil(table.remove(id))
    XCTAssertEqual(table.count, 0)
    XCTAssertNil(table.find(f))
  }

  func testDuplicateTupleIsNeverMerged() {
    let storage = Storage(capacity: 4)
    let table = format(storage, capacity: 4)
    XCTAssertNotNil(table.insert(flow(2)))
    XCTAssertNil(table.insert(flow(2)))
    XCTAssertEqual(table.count, 1)
  }

  func testFullTableRefusesInsertion() {
    let storage = Storage(capacity: 2)
    let table = format(storage, capacity: 2)
    XCTAssertNotNil(table.insert(flow(2)))
    XCTAssertNotNil(table.insert(flow(3)))
    XCTAssertNil(table.insert(flow(4)))
    XCTAssertEqual(table.count, 2)
  }

  func testRemovedSlotIsHandedOutNext() {
    let storage = Storage(capacity: 4)
    let table = format(storage, capacity: 4)
    let first = table.insert(flow(2))!
    _ = table.insert(flow(3))!
    let freed = table.remove(first)!
    XCTAssertEqual(table.nextFreeSlot, freed)
    let reused = table.insert(flow(4))!
    XCTAssertEqual(table.slot(of: reused), freed)
  }

  func testStaleIdNeverNamesTheNewOccupant() {
    let storage = Storage(capacity: 4)
    let table = format(storage, capacity: 4)
    let first = table.insert(flow(2))!
    _ = table.remove(first)
    let second = table.insert(flow(4))!
    XCTAssertNotEqual(first, second)
    XCTAssertNil(table.slot(of: first))
    XCTAssertNil(table.flow(of: first))
    XCTAssertNil(table.remove(first))
    XCTAssertEqual(table.flow(of: second), flow(4))
  }

  func testGenerationSurvivesManyReuses() {
    let storage = Storage(capacity: 1)
    let table = format(storage, capacity: 1)
    var ids: [UInt64] = []
    for round in 0..<8 {
      guard let id = table.insert(flow(UInt64(round + 2))) else {
        return XCTFail("a freed slot admits again")
      }
      ids.append(id)
      XCTAssertNotNil(table.remove(id))
    }
    // Every id one slot handed out is distinct.
    XCTAssertEqual(Set(ids).count, ids.count)
  }

  func testBackwardShiftDeletionKeepsProbeRunsIntact() {
    // Insert many streams, remove a fraction in order, and prove every
    // remaining stream still demultiplexes to its own id.
    let storage = Storage(capacity: 32)
    let table = format(storage, capacity: 32)
    var live: [(TcpFlow, UInt64)] = []
    for i in 0..<32 {
      let f = flow(UInt64(i + 2), port: UInt16(1024 + i))
      guard let id = table.insert(f) else { return XCTFail("insert \(i)") }
      live.append((f, id))
    }
    for i in stride(from: 0, to: 32, by: 3) {
      XCTAssertNotNil(table.remove(live[i].1))
    }
    for (i, pair) in live.enumerated() where i % 3 != 0 {
      XCTAssertEqual(table.find(pair.0), pair.1, "stream \(i) lost to a probe gap")
    }
    XCTAssertEqual(table.count, 32 - 11)
  }

  func testAttachingValidatesGeometry() {
    let storage = Storage(capacity: 4)
    _ = format(storage, capacity: 4)
    XCTAssertNotNil(FlowTable(attaching: storage.words))
    storage.words[1] = 0
    XCTAssertNil(FlowTable(attaching: storage.words))
  }

  func testMovePreservesSlotsGenerationsAndIds() {
    let small = Storage(capacity: 2)
    let table = format(small, capacity: 2)
    let first = table.insert(flow(2))!
    let second = table.insert(flow(3))!
    // Free slot 0 and reuse it, so the move must carry a bumped generation.
    _ = table.remove(first)
    let third = table.insert(flow(4))!
    let secondSlot = table.slot(of: second)!
    let thirdSlot = table.slot(of: third)!
    let big = Storage(capacity: 8)
    let larger = format(big, capacity: 8)
    XCTAssertTrue(table.move(into: larger))
    XCTAssertEqual(table.count, 0)
    XCTAssertEqual(larger.count, 2)
    XCTAssertEqual(larger.flow(of: second), flow(3))
    XCTAssertEqual(larger.flow(of: third), flow(4))
    // The id retired before the move stays stale in the new table.
    XCTAssertNil(larger.flow(of: first))
    XCTAssertEqual(larger.slot(of: second), secondSlot)
    XCTAssertEqual(larger.slot(of: third), thirdSlot)
  }

  func testMoveIntoOccupiedOrSmallerTableIsRefused() {
    let small = Storage(capacity: 2)
    let table = format(small, capacity: 2)
    _ = table.insert(flow(2))!
    let other = Storage(capacity: 2)
    let occupied = format(other, capacity: 2)
    _ = occupied.insert(flow(9))!
    XCTAssertFalse(table.move(into: occupied))
    let tiny = Storage(capacity: 1)
    let smaller = format(tiny, capacity: 1)
    XCTAssertFalse(table.move(into: smaller))
    // Nothing moved: the source still holds its stream.
    XCTAssertEqual(table.count, 1)
  }

  func testMoveFromEmptyTableIsEmpty() {
    let small = Storage(capacity: 2)
    let table = format(small, capacity: 2)
    let big = Storage(capacity: 4)
    let larger = format(big, capacity: 4)
    XCTAssertTrue(table.move(into: larger))
    XCTAssertEqual(larger.count, 0)
    // Insertion after the move uses the larger table's slot order.
    XCTAssertNotNil(larger.insert(flow(2)))
  }

  func testSlotOrderWalkVisitsEveryStream() {
    let storage = Storage(capacity: 8)
    let table = format(storage, capacity: 8)
    var inserted: Set<UInt64> = []
    for i in 0..<6 {
      inserted.insert(table.insert(flow(UInt64(i + 2), port: UInt16(2000 + i)))!)
    }
    var walked: Set<UInt64> = []
    for slot in 0..<8 {
      if let id = table.id(atSlot: slot) { walked.insert(id) }
    }
    XCTAssertEqual(walked, inserted)
  }
}

