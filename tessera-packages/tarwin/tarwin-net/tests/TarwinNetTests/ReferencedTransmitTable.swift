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
      byteCount: objectBytes, alignment: MemoryLayout<ReferencedTransmit>.alignment)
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

    XCTAssertEqual(table.remove(7)?.packet, [1])
    XCTAssertNil(table.record(7))
    XCTAssertTrue(table.insert(pin: 9, record: record(3)))
    XCTAssertEqual(table.record(9)?.packet, [3])
  }

  func testWorkerRegistryRefusesBeyondExplicitFixedCapacity() {
    let worker = NetWorker(
      capacity: 4, interface: 1, epoch: 1, entropy: { (3, nil) }, referencedTransmitCapacity: 1)
    XCTAssertEqual(worker.referencedTransmitCapacity, 1)
    XCTAssertTrue(
      worker.registerReferencedTransmit(
        pin: 1, vectors: [NetDmaVector(address: 1, bytes: 1)], packet: [0x45]))
    XCTAssertFalse(
      worker.registerReferencedTransmit(
        pin: 2, vectors: [NetDmaVector(address: 2, bytes: 1)], packet: [0x45]))
    XCTAssertEqual(worker.referencedTransmitPacket(pin: 1), [0x45])
    worker.referencedTransmitForgetter()(1)
    XCTAssertNil(worker.referencedTransmitPacket(pin: 1))
    XCTAssertTrue(
      worker.registerReferencedTransmit(
        pin: 2, vectors: [NetDmaVector(address: 2, bytes: 1)], packet: [0x45]))
  }
}
