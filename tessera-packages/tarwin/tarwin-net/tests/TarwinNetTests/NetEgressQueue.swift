import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class NetEgressQueueTests: XCTestCase {
  private func egress(_ flow: UInt64, bytes: Int = 1) -> NetEgress {
    NetEgress(
      connection: flow, bytes: [UInt8](repeating: UInt8(truncatingIfNeeded: flow), count: bytes),
      notBefore: 0, flow: flow, background: false)
  }

  private func makeQueue(
    capacity: Int = 2, byteCapacity: Int = 8
  ) -> (
    NetEgressQueue, UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>,
    UnsafeMutableRawBufferPointer
  ) {
    let objectBytes = NetEgressQueue.objectBytes(capacity: capacity)!
    let wordCount = NetEgressQueue.storageWords(capacity: capacity)!
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<NetEgressFacts>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCapacity, alignment: 8)
    return (
      NetEgressQueue(formatting: objects, words: words, bytes: bytes, capacity: capacity)!,
      objects, words, bytes
    )
  }

  private func release(
    _ queue: NetEgressQueue, _ objects: UnsafeMutableRawBufferPointer,
    _ words: UnsafeMutableBufferPointer<UInt64>, _ bytes: UnsafeMutableRawBufferPointer
  ) {
    queue.removeAll()
    words.deallocate()
    bytes.deallocate()
    objects.deallocate()
  }

  func testFifoCapacityAndSlotReuse() {
    let (queue, objects, words, bytes) = makeQueue()
    defer { release(queue, objects, words, bytes) }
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

  func testFixedByteMemoryIsIndependentBackpressure() {
    let (queue, objects, words, bytes) = makeQueue(capacity: 3, byteCapacity: 8)
    defer { release(queue, objects, words, bytes) }
    XCTAssertTrue(queue.enqueue(egress(1, bytes: 5)))
    XCTAssertEqual(queue.bytesQueued, 5)
    XCTAssertFalse(queue.enqueue(egress(2, bytes: 4)))
    XCTAssertEqual(queue.count, 1)
    XCTAssertTrue(queue.enqueue(egress(2, bytes: 3)))
    XCTAssertEqual(queue.bytesQueued, 8)
    XCTAssertFalse(queue.enqueue(egress(3)))
    XCTAssertEqual(queue.dequeue()?.bytes, [1, 1, 1, 1, 1])
    XCTAssertTrue(queue.enqueue(egress(3, bytes: 4)))
    XCTAssertEqual(queue.dequeue()?.bytes, [2, 2, 2])
    XCTAssertEqual(queue.dequeue()?.bytes, [3, 3, 3, 3])
    XCTAssertEqual(queue.bytesQueued, 0)
  }

  func testByteRingWrapPreservesExactFrameAndMetadata() {
    let (queue, objects, words, bytes) = makeQueue(capacity: 3, byteCapacity: 8)
    defer { release(queue, objects, words, bytes) }
    XCTAssertTrue(queue.enqueue(egress(1, bytes: 4)))
    XCTAssertTrue(queue.enqueue(egress(2, bytes: 2)))
    XCTAssertEqual(queue.dequeue()?.flow, 1)
    let reference = TcpReference(source: 19, offset: 24, count: 300)
    let wrapped = NetEgress(
      connection: 44, bytes: [9, 8, 7, 6], notBefore: 77, flow: 88,
      background: true, tcpSegmentSize: 1200, packetMark: 99,
      payloadReference: reference, referenceChecksumPartial: true,
      udpChecksumPartial: true)
    XCTAssertTrue(queue.enqueue(wrapped))
    XCTAssertEqual(queue.dequeue()?.flow, 2)
    guard let frame = queue.first() else { return XCTFail("wrapped frame missing") }
    XCTAssertEqual(frame.first.count + frame.second.count, 4)
    XCTAssertGreaterThan(frame.second.count, 0, "test geometry must wrap the byte ring")
    XCTAssertEqual(frame.frameBytes, 304)
    XCTAssertEqual(frame.facts.connection, 44)
    XCTAssertEqual(frame.facts.notBefore, 77)
    XCTAssertEqual(frame.facts.flow, 88)
    XCTAssertTrue(frame.facts.background)
    XCTAssertEqual(frame.facts.tcpSegmentSize, 1200)
    XCTAssertEqual(frame.facts.packetMark, 99)
    XCTAssertEqual(frame.facts.payloadReference, reference)
    XCTAssertTrue(frame.facts.referenceChecksumPartial)
    XCTAssertTrue(frame.facts.udpChecksumPartial)
    var copy = [UInt8](repeating: 0, count: 4)
    copy.withUnsafeMutableBytes {
      var writer = PacketWriter($0)
      XCTAssertTrue(frame.write(to: &writer))
    }
    XCTAssertEqual(copy, [9, 8, 7, 6])
    let hosted = queue.dequeue()
    XCTAssertEqual(hosted?.bytes, [9, 8, 7, 6])
    XCTAssertEqual(hosted?.payloadReference, reference)
    XCTAssertNil(queue.first())
  }

  func testInvalidPublicationFactsAreRefusedWithoutConsumingStorage() {
    let (queue, objects, words, bytes) = makeQueue()
    defer { release(queue, objects, words, bytes) }
    XCTAssertFalse(queue.enqueue(egress(0)))
    XCTAssertFalse(
      queue.enqueue(
        NetEgress(
          connection: 1, bytes: [1], notBefore: 0, flow: 2, background: false,
          referenceChecksumPartial: true)))
    XCTAssertFalse(
      queue.enqueue(
        NetEgress(
          connection: 1, bytes: [1], notBefore: 0, flow: 2, background: false,
          payloadReference: TcpReference(source: 0, offset: 0, count: 1))))
    XCTAssertFalse(
      queue.enqueue(
        NetEgress(
          connection: 1, bytes: [1], notBefore: 0, flow: 2, background: false,
          payloadReference: TcpReference(source: 3, offset: -1, count: 1))))
    XCTAssertFalse(
      queue.enqueue(
        NetEgress(
          connection: 1, bytes: [1], notBefore: 0, flow: 2, background: false,
          payloadReference: TcpReference(source: 3, offset: 0, count: Int.max))))
    XCTAssertFalse(
      queue.enqueue(
        NetEgress(
          connection: 1, bytes: [1], notBefore: 0, flow: 2, background: false,
          payloadReference: TcpReference(source: 3, offset: 1, count: Int.max))))
    XCTAssertEqual(queue.count, 0)
    XCTAssertEqual(queue.bytesQueued, 0)
    XCTAssertTrue(queue.enqueue(egress(2)))
  }

  func testZeroByteMemoryDoesNotFormatAnEgressQueue() {
    let (_, objects, words, bytes) = makeQueue(capacity: 1, byteCapacity: 1)
    let noBytes = UnsafeMutableRawBufferPointer(rebasing: bytes[0..<0])
    XCTAssertNil(NetEgressQueue(formatting: objects, words: words, bytes: noBytes, capacity: 1))
    bytes.deallocate()
    words.deallocate()
    objects.deallocate()
  }

  func testAttachAndMovePreserveFixedOrder() {
    let (queue, objects, words, bytes) = makeQueue(capacity: 2, byteCapacity: 8)
    defer { release(queue, objects, words, bytes) }
    XCTAssertTrue(queue.enqueue(egress(1, bytes: 2)))
    XCTAssertTrue(queue.enqueue(egress(2, bytes: 3)))
    let attached = NetEgressQueue(attaching: objects, words: words, bytes: bytes)
    XCTAssertEqual(attached?.count, 2)
    XCTAssertEqual(attached?.first()?.facts.flow, 1)

    let (destination, destinationObjects, destinationWords, destinationBytes) = makeQueue(
      capacity: 3, byteCapacity: 8)
    defer { release(destination, destinationObjects, destinationWords, destinationBytes) }
    XCTAssertTrue(queue.move(into: destination))
    XCTAssertEqual(queue.count, 0)
    XCTAssertEqual(destination.count, 2)
    XCTAssertEqual(destination.dequeue()?.flow, 1)
    XCTAssertEqual(destination.dequeue()?.bytes, [2, 2, 2])
    XCTAssertNil(destination.dequeue())
  }

  func testDriverQueueFullnessIsTransmitBackpressure() {
    let worker = NetWorker(
      capacity: 4, interface: 1, epoch: 1, entropy: { (9, nil) }, driverQueueCapacity: 1,
      driverQueueByteCapacity: 4)
    XCTAssertEqual(worker.driverQueueCapacity, 1)
    XCTAssertEqual(worker.driverQueueByteCapacity, 4)
    XCTAssertTrue(worker.publishEgress(egress(1)))
    XCTAssertFalse(worker.publishEgress(egress(2)))
    XCTAssertEqual(worker.drainDriver().map(\.flow), [1])
    XCTAssertTrue(worker.publishEgress(egress(2)))
    XCTAssertEqual(worker.drainDriver().map(\.flow), [2])
  }

  func testWorkerDriverFrameCanBeConsumedWithoutHostedCopy() {
    let worker = NetWorker(
      capacity: 4, interface: 1, epoch: 1, entropy: { (9, nil) },
      driverQueueCapacity: 2, driverQueueByteCapacity: 8)
    XCTAssertTrue(worker.publishEgress(egress(7, bytes: 3)))
    XCTAssertEqual(worker.driverQueueCount, 1)
    XCTAssertEqual(worker.driverQueueBytesQueued, 3)
    let seen = worker.withFirstDriverFrame { frame in
      var sum = 0
      var at = 0
      while at < frame.first.count {
        sum += Int(frame.first[at])
        at += 1
      }
      at = 0
      while at < frame.second.count {
        sum += Int(frame.second[at])
        at += 1
      }
      return (frame.length, sum, frame.facts.flow, frame.facts.connection)
    }
    // Three copied bytes of value 7 each: the fixed frame carries exactly
    // the published prefix and its facts.
    XCTAssertEqual(seen?.0, 3)
    XCTAssertEqual(seen?.1, 21)
    XCTAssertEqual(seen?.2, 7)
    XCTAssertEqual(seen?.3, 7)
    XCTAssertTrue(worker.removeFirstDriverFrame())
    XCTAssertEqual(worker.driverQueueCount, 0)
    XCTAssertEqual(worker.driverQueueBytesQueued, 0)
    XCTAssertNil(worker.withFirstDriverFrame { $0.length })
    XCTAssertFalse(worker.removeFirstDriverFrame())
  }

  func testDriverByteFullnessIsTransmitBackpressure() {
    let worker = NetWorker(
      capacity: 4, interface: 1, epoch: 1, entropy: { (9, nil) }, driverQueueCapacity: 2,
      driverQueueByteCapacity: 3)
    XCTAssertTrue(worker.publishEgress(egress(1, bytes: 2)))
    XCTAssertFalse(worker.publishEgress(egress(2, bytes: 2)))
    XCTAssertTrue(worker.publishEgress(egress(2)))
    XCTAssertEqual(worker.drainDriver().map(\.flow), [1, 2])
  }
}
