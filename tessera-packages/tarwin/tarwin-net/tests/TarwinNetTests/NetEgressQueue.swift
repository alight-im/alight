import XCTest

@testable import TarwinNet

final class NetEgressQueueTests: XCTestCase {
  private func egress(_ flow: UInt64) -> NetEgress {
    NetEgress(connection: flow, bytes: [UInt8(truncatingIfNeeded: flow)], notBefore: 0, flow: flow,
      background: false)
  }

  private func makeQueue(
    capacity: Int = 2
  ) -> (NetEgressQueue, UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) {
    let objectBytes = NetEgressQueue.objectBytes(capacity: capacity)!
    let wordCount = NetEgressQueue.storageWords(capacity: capacity)!
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<NetEgress>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    return (NetEgressQueue(formatting: objects, words: words, capacity: capacity)!, objects, words)
  }

  func testFifoCapacityAndSlotReuse() {
    let (queue, objects, words) = makeQueue()
    defer {
      queue.removeAll()
      words.deallocate()
      objects.deallocate()
    }
    XCTAssertTrue(queue.enqueue(egress(1)))
    XCTAssertTrue(queue.enqueue(egress(2)))
    XCTAssertFalse(queue.enqueue(egress(3)))
    XCTAssertEqual(queue.count, 2)
    XCTAssertEqual(queue.dequeue()?.flow, 1)
    XCTAssertTrue(queue.enqueue(egress(3)))
    XCTAssertEqual(queue.dequeue()?.flow, 2)
    XCTAssertEqual(queue.dequeue()?.flow, 3)
    XCTAssertNil(queue.dequeue())
  }

  func testDriverQueueFullnessIsTransmitBackpressure() {
    let worker = NetWorker(
      capacity: 4, interface: 1, epoch: 1, entropy: { (9, nil) }, driverQueueCapacity: 1)
    XCTAssertEqual(worker.driverQueueCapacity, 1)
    XCTAssertTrue(worker.publishEgress(egress(1)))
    XCTAssertFalse(worker.publishEgress(egress(2)))
    XCTAssertEqual(worker.drainDriver().map(\.flow), [1])
    XCTAssertTrue(worker.publishEgress(egress(2)))
    XCTAssertEqual(worker.drainDriver().map(\.flow), [2])
  }
}
