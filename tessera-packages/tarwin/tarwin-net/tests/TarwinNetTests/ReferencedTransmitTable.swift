import TarwinNetWire
import XCTest

@testable import TarwinNet

final class ReferencedTransmitTableTests: XCTestCase {
  private func record(_ byte: UInt8) -> ReferencedTransmit {
    ReferencedTransmit(
      vectors: [NetDmaVector(address: 0x1000, bytes: 1)], packet: [byte])
  }

  private func makeTable(
    capacity: Int = 2
  ) -> (ReferencedTransmitTable, UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) {
    let objectBytes = ReferencedTransmitTable.objectBytes(capacity: capacity)!
    let wordCount = ReferencedTransmitTable.storageWords(capacity: capacity)!
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<NetDmaVector>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    return (
      ReferencedTransmitTable(formatting: objects, words: words, capacity: capacity)!, objects, words
    )
  }

  func testExactPinLookupCapacityAndReuse() {
    let (table, objects, words) = makeTable()
    defer {
      table.removeAll()
      words.deallocate()
      objects.deallocate()
    }
    XCTAssertTrue(table.insert(pin: 7, record: record(1)))
    XCTAssertTrue(table.insert(pin: 8, record: record(2)))
    XCTAssertFalse(table.insert(pin: 9, record: record(3)))
    XCTAssertFalse(table.insert(pin: 7, record: record(4)))
    XCTAssertEqual(table.count, 2)
    XCTAssertEqual(table.record(7)?.packet, [1])
    XCTAssertEqual(table.record(8)?.vectors.first?.bytes, 1)
    XCTAssertNil(table.record(9))
    let attached = ReferencedTransmitTable(attaching: objects, words: words)
    XCTAssertEqual(attached?.count, 2)
    XCTAssertEqual(attached?.record(7)?.vectors, [NetDmaVector(address: 0x1000, bytes: 1)])

    XCTAssertTrue(table.remove(7))
    XCTAssertNil(table.record(7))
    XCTAssertTrue(table.insert(pin: 9, record: record(3)))
    XCTAssertEqual(table.record(9)?.packet, [3])
  }

  func testSharedVectorPoolIsExactBackpressureAndReusedInOrder() {
    let (table, objects, words) = makeTable()
    defer {
      table.removeAll()
      words.deallocate()
      objects.deallocate()
    }
    // The first DMA vector covers the contiguous header exactly, so its
    // byte count is the one-byte packet these registrations carry.
    let six = (0..<6).map { NetDmaVector(address: UInt64(0x1000 + $0 * 16), bytes: $0 == 0 ? 1 : 7) }
    let three = (0..<3).map { NetDmaVector(address: UInt64(0x2000 + $0 * 16), bytes: $0 == 0 ? 1 : 9) }
    XCTAssertTrue(table.insert(pin: 11, record: ReferencedTransmit(vectors: six, packet: [0x45])))
    // The default geometry has only eight shared vector slots for two pins:
    // the second pin has a record slot but not enough shared logical vector
    // slots, so registration is fixed-memory backpressure.
    XCTAssertFalse(table.insert(pin: 12, record: ReferencedTransmit(vectors: three, packet: [0x45])))
    XCTAssertNil(table.record(12))
    XCTAssertTrue(table.remove(11))
    XCTAssertTrue(table.insert(pin: 12, record: ReferencedTransmit(vectors: three, packet: [0x46])))
    XCTAssertEqual(table.record(12)?.vectors, three)
    XCTAssertEqual(table.record(12)?.packet, [0x46])
  }

  func testVectorOrderIsLogicalWhenSlotsAreReusedInterleaved() {
    let (table, objects, words) = makeTable()
    defer {
      table.removeAll()
      words.deallocate()
      objects.deallocate()
    }
    // First-vector byte counts cover the one-byte headers exactly; the
    // payload fragments behind them carry the scatter shape being tested.
    func vectors(_ base: UInt64, _ count: Int) -> [NetDmaVector] {
      (0..<count).map { NetDmaVector(address: base + UInt64($0 * 16), bytes: $0 == 0 ? 1 : 5) }
    }
    XCTAssertTrue(table.insert(pin: 41, record: ReferencedTransmit(vectors: vectors(0x1000, 2), packet: [0x45])))
    XCTAssertTrue(table.insert(pin: 42, record: ReferencedTransmit(vectors: vectors(0x2000, 2), packet: [0x45])))
    XCTAssertTrue(table.remove(41))
    let replacement = vectors(0x3000, 3)
    XCTAssertTrue(table.insert(pin: 43, record: ReferencedTransmit(vectors: replacement, packet: [0x46])))
    XCTAssertEqual(table.record(43)?.vectors, replacement)
    XCTAssertEqual(table.record(42)?.vectors, vectors(0x2000, 2))
  }

  func testOversizedHeaderIsRefusedBeforeConsumingFixedStorage() {
    let (table, objects, words) = makeTable()
    defer {
      table.removeAll()
      words.deallocate()
      objects.deallocate()
    }
    let oversized = [UInt8](repeating: 0x60, count: ReferencedTransmitTable.packetBytesPerTransmit + 1)
    XCTAssertFalse(
      table.insert(
        pin: 21,
        record: ReferencedTransmit(
          vectors: [NetDmaVector(address: 0x3000, bytes: 1)], packet: oversized)))
    XCTAssertEqual(table.count, 0)
    XCTAssertTrue(table.insert(pin: 21, record: record(0x60)))
    XCTAssertEqual(table.record(21)?.packet, [0x60])
  }

  func testHeaderVectorMismatchIsRefusedBeforeConsumingFixedStorage() {
    let (table, objects, words) = makeTable()
    defer {
      table.removeAll()
      words.deallocate()
      objects.deallocate()
    }
    XCTAssertFalse(
      table.insert(
        pin: 25,
        record: ReferencedTransmit(
          vectors: [NetDmaVector(address: 0x3000, bytes: 2)], packet: [0x45])))
    XCTAssertEqual(table.count, 0)
    XCTAssertFalse(
      table.insert(
        pin: 25,
        record: ReferencedTransmit(
          vectors: [
            NetDmaVector(address: 0x3000, bytes: 1),
            NetDmaVector(address: 0x4000, bytes: 0),
          ], packet: [0x45])))
    XCTAssertFalse(
      table.insert(
        pin: 25,
        record: ReferencedTransmit(
          vectors: [
            NetDmaVector(address: 0x3000, bytes: 1),
            NetDmaVector(address: UInt64.max, bytes: 2),
          ], packet: [0x45])))
    XCTAssertEqual(table.count, 0)
    XCTAssertTrue(table.insert(pin: 25, record: record(0x45)))
  }

  func testExplicitSharedVectorCapacityIsHonored() {
    guard let objectBytes = ReferencedTransmitTable.objectBytes(capacity: 3, vectorCapacity: 3),
      let wordCount = ReferencedTransmitTable.storageWords(capacity: 3, vectorCapacity: 3)
    else {
      XCTFail("fixed table memory does not format")
      return
    }
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<NetDmaVector>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    guard let table = ReferencedTransmitTable(
      formatting: objects, words: words, capacity: 3, vectorCapacity: 3)
    else {
      words.deallocate()
      objects.deallocate()
      XCTFail("fixed table memory does not format")
      return
    }
    defer {
      table.removeAll()
      words.deallocate()
      objects.deallocate()
    }
    XCTAssertEqual(table.capacity, 3)
    XCTAssertEqual(table.vectorCapacity, 3)
    XCTAssertTrue(table.insert(pin: 31, record: record(0x45)))
    XCTAssertTrue(table.insert(pin: 32, record: ReferencedTransmit(
      vectors: [NetDmaVector(address: 0x2000, bytes: 1), NetDmaVector(address: 0x3000, bytes: 2)],
      packet: [0x45])))
    // A pin slot remains free, but all three vector slots are already live.
    XCTAssertFalse(table.insert(pin: 33, record: record(0x45)))
    XCTAssertNil(table.record(33))
  }

  func testWorkerRegistryRefusesBeyondExplicitFixedCapacity() {
    let worker = NetWorker(
      capacity: 4, interface: 1, epoch: 1, entropy: { (3, nil) },
      referencedTransmitCapacity: 1, referencedTransmitVectorCapacity: 2)
    XCTAssertEqual(worker.referencedTransmitCapacity, 1)
    XCTAssertEqual(worker.referencedTransmitVectorCapacity, 2)
    XCTAssertTrue(
      worker.registerReferencedTransmit(
        pin: 1, vectors: [NetDmaVector(address: 1, bytes: 1)], packet: [0x45]))
    XCTAssertFalse(
      worker.registerReferencedTransmit(
        pin: 2, vectors: [NetDmaVector(address: 2, bytes: 1)], packet: [0x45]))
    XCTAssertEqual(worker.referencedTransmitPacket(pin: 1), [0x45])
    var scopedVectors: [NetDmaVector] = []
    XCTAssertTrue(worker.forEachReferencedTransmitVector(pin: 1) { scopedVectors.append($0) })
    XCTAssertEqual(scopedVectors, [NetDmaVector(address: 1, bytes: 1)])
    XCTAssertEqual(worker.withReferencedTransmitPacket(pin: 1) { $0.count }, 1)
    worker.referencedTransmitForgetter()(1)
    XCTAssertNil(worker.referencedTransmitPacket(pin: 1))
    XCTAssertFalse(worker.forEachReferencedTransmitVector(pin: 1) { _ in })
    XCTAssertTrue(
      worker.registerReferencedTransmit(
        pin: 2, vectors: [NetDmaVector(address: 2, bytes: 1)], packet: [0x45]))
  }

  func testZeroPinAndEmptyShapesAreRefusedWithoutConsumingFixedStorage() {
    let (table, objects, words) = makeTable()
    defer {
      table.removeAll()
      words.deallocate()
      objects.deallocate()
    }
    // Pin zero is never a valid registration: it is the empty-list encoding
    // of the fixed storage itself.
    XCTAssertFalse(table.insert(pin: 0, record: record(0x45)))
    // A transmit without vectors carries no DMA shape the driver can
    // publish, and one without header bytes carries no wire evidence.
    XCTAssertFalse(
      table.insert(pin: 51, record: ReferencedTransmit(vectors: [], packet: [0x45])))
    XCTAssertFalse(
      table.insert(
        pin: 51, record: ReferencedTransmit(
          vectors: [NetDmaVector(address: 0x1000, bytes: 1)], packet: [])))
    XCTAssertEqual(table.count, 0)
    XCTAssertFalse(table.contains(0))
    XCTAssertFalse(table.contains(51))
    // None of the refusals consumed pin or vector slots.
    XCTAssertTrue(table.insert(pin: 51, record: record(0x45)))
    XCTAssertTrue(table.insert(pin: 52, record: record(0x46)))
    XCTAssertEqual(table.count, 2)
  }

  func testScopedViewsFollowRegistrationOrderAndAbsentPins() {
    let (table, objects, words) = makeTable()
    defer {
      table.removeAll()
      words.deallocate()
      objects.deallocate()
    }
    let chain = [
      NetDmaVector(address: 0x1000, bytes: 2),
      NetDmaVector(address: 0x2000, bytes: 3),
      NetDmaVector(address: 0x3000, bytes: 4),
    ]
    XCTAssertTrue(table.insert(pin: 61, record: ReferencedTransmit(
      vectors: [
        NetDmaVector(address: 0x1000, bytes: 1),
        chain[1], chain[2],
      ], packet: [0x60])))
    XCTAssertEqual(table.vectorCount(61), 3)
    XCTAssertNil(table.vectorCount(62))
    var visited: [NetDmaVector] = []
    XCTAssertTrue(table.forEachVector(61) { visited.append($0) })
    XCTAssertEqual(visited, [NetDmaVector(address: 0x1000, bytes: 1), chain[1], chain[2]])
    XCTAssertFalse(table.forEachVector(62) { _ in })
    XCTAssertEqual(table.withPacketBytes(61) { $0.count }, 1)
    XCTAssertEqual(table.withPacketBytes(61) { $0[0] }, 0x60)
    XCTAssertNil(table.withPacketBytes(62) { $0.count })
    // Removal of one pin is exact: the absent-pin answers appear without
    // disturbing any other registration's scoped views.
    XCTAssertFalse(table.remove(62))
    XCTAssertTrue(table.insert(pin: 62, record: record(0x61)))
    XCTAssertTrue(table.remove(61))
    XCTAssertNil(table.vectorCount(61))
    XCTAssertFalse(table.forEachVector(61) { _ in })
    XCTAssertEqual(table.vectorCount(62), 1)
    var remaining: [NetDmaVector] = []
    XCTAssertTrue(table.forEachVector(62) { remaining.append($0) })
    XCTAssertEqual(remaining, [NetDmaVector(address: 0x1000, bytes: 1)])
  }

  func testRemoveAllReturnsEveryPinAndVectorSlotToTheFixedPools() {
    let (table, objects, words) = makeTable()
    defer {
      table.removeAll()
      words.deallocate()
      objects.deallocate()
    }
    let wide = (0..<4).map { NetDmaVector(address: UInt64(0x4000 + $0 * 16), bytes: 2) }
    XCTAssertTrue(table.insert(pin: 71, record: ReferencedTransmit(
      vectors: [NetDmaVector(address: 0x4000, bytes: 1), wide[1], wide[2], wide[3]],
      packet: [0x45])))
    XCTAssertTrue(table.insert(pin: 72, record: record(0x46)))
    table.removeAll()
    XCTAssertEqual(table.count, 0)
    XCTAssertNil(table.record(71))
    // The full default geometry is available again: two pins of four
    // vectors each fit exactly as they did before the first registration.
    XCTAssertTrue(table.insert(pin: 73, record: ReferencedTransmit(
      vectors: [NetDmaVector(address: 0x5000, bytes: 1), wide[1], wide[2], wide[3]],
      packet: [0x47])))
    XCTAssertTrue(table.insert(pin: 74, record: ReferencedTransmit(
      vectors: [NetDmaVector(address: 0x6000, bytes: 1), wide[1], wide[2], wide[3]],
      packet: [0x48])))
    XCTAssertEqual(table.count, 2)
  }
}
