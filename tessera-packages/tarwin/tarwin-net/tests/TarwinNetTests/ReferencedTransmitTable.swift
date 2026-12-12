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
    let six = (0..<6).map { NetDmaVector(address: UInt64(0x1000 + $0 * 16), bytes: 7) }
    let three = (0..<3).map { NetDmaVector(address: UInt64(0x2000 + $0 * 16), bytes: 9) }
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
    func vectors(_ base: UInt64, _ count: Int) -> [NetDmaVector] {
      (0..<count).map { NetDmaVector(address: base + UInt64($0 * 16), bytes: 5) }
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
}
