import Synchronization
import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import XCTest

@testable import TarwinBlock

/// Behavioral evidence for the driver side of the block control ring: exact
/// registration-first ordering, health coalescing under backpressure, fixed
/// retry after capacity and terminal treatment of endpoint corruption.
final class BlockControlWriterTests: XCTestCase {
  private func registration() -> BlockDeviceRegistration {
    let limits = BlockLimits(
      capacity: 4096, blockBytes: 4096, maxVectors: 8, flush: true, fua: true,
      discard: true, zero: true, readOnly: false,
      physicalBlockBytes: 4096, optimalTransferBlocks: 16, writeCache: .writeBack)!
    return BlockDeviceRegistration(limits: limits, queueCount: 2, queueDepth: 8)!
  }

  private func health(_ generation: UInt64) -> BlockDeviceHealth {
    BlockDeviceHealth(
      generation: generation, wearMilliPercent: 100, temperatureMilliKelvin: 300_000,
      mediaErrors: 0, selfTest: .passed)!
  }

  private func withControlRing<R>(
    _ body: (IoRingMapping, UnsafeMutableRawBufferPointer) -> R
  ) -> R {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { memory.deallocate() }
    guard let mapping = IoRingMapping(initializing: memory, count: 64, stride: 64) else {
      XCTFail("fresh control ring did not initialize")
      fatalError("unreachable")
    }
    return body(mapping, memory)
  }

  private func withControl<R>(_ body: (inout BlockDeviceControl) -> R) -> R {
    var slotStorage = (0..<4).map { _ in BlockDeviceControlSlot() }
    var bucketStorage = [Int32](repeating: -1, count: 4)
    return slotStorage.withUnsafeMutableBufferPointer { slots in
      bucketStorage.withUnsafeMutableBufferPointer { buckets in
        var control = BlockDeviceControl(slots: slots, buckets: buckets)!
        return body(&control)
      }
    }
  }

  func testWriterPublishesRegistrationBeforeHealthThroughRealControlRing() {
    let shape = registration()
    let outcome = withControl { control in
      withControlRing { mapping, _ in
        guard let producer = mapping.endpoint(completion: false, producer: true),
          var consumer = mapping.endpoint(completion: false, producer: false)
        else { fatalError("fresh control ring endpoints did not attach") }
        var writer = BlockControlWriter(registration: shape, ring: producer)
        XCTAssertTrue(writer.reportHealth(health(1)))
        XCTAssertTrue(writer.hasPendingWork)
        let published = writer.drain(budget: 4)
        var session = BlockControlSession(device: 10, driver: 20, role: .initial)!
        var events: [BlockControlSessionEvent] = []
        let consumed = session.drain(ring: &consumer, control: &control, budget: 4) {
          events.append($0)
        }
        return (
          published, consumed, events, control.registration(for: 10), control.health(for: 10),
          writer.hasPendingWork
        )
      }
    }
    XCTAssertEqual(outcome.0, BlockControlWriteDrain(count: 2, notifyPeer: false, stop: .idle))
    XCTAssertEqual(outcome.1, BlockControlDrain(count: 2, notifyPeer: false, stop: .idle))
    XCTAssertEqual(outcome.2, [.registered(shape), .health(health(1))])
    XCTAssertEqual(outcome.3, shape)
    XCTAssertEqual(outcome.4, health(1))
    XCTAssertFalse(outcome.5)
  }

  func testUnpublishedHealthIsCoalescedNewestFirstWithoutReordering() {
    let outcome = withControl { control in
      withControlRing { mapping, _ in
        guard let producer = mapping.endpoint(completion: false, producer: true),
          var consumer = mapping.endpoint(completion: false, producer: false)
        else { fatalError("fresh control ring endpoints did not attach") }
        var writer = BlockControlWriter(registration: registration(), ring: producer)
        XCTAssertTrue(writer.reportHealth(health(1)))
        XCTAssertTrue(writer.reportHealth(health(2)))
        XCTAssertFalse(writer.reportHealth(health(2)))
        XCTAssertTrue(writer.reportHealth(health(4)))
        XCTAssertFalse(writer.reportHealth(health(3)))
        XCTAssertEqual(writer.newestHealthGeneration, 4)
        _ = writer.drain(budget: 4)
        var session = BlockControlSession(device: 10, driver: 20, role: .initial)!
        var events: [BlockControlSessionEvent] = []
        _ = session.drain(ring: &consumer, control: &control, budget: 8) { events.append($0) }
        return events
      }
    }
    XCTAssertEqual(outcome.count, 2)
    XCTAssertEqual(outcome.last, .health(health(4)))
  }

  func testCapacityLeavesTheSameControlRecordForBoundedRetry() {
    let outcome = withControlRing { mapping, _ in
      guard var producer = mapping.endpoint(completion: false, producer: true),
        var consumer = mapping.endpoint(completion: false, producer: false)
      else { fatalError("fresh control ring endpoints did not attach") }
      // Fill the real ring to capacity. The writer then sees ordinary
      // backpressure rather than losing or mutating its first record.
      let filler = BlockDeviceHealth(
        generation: 1, wearMilliPercent: UInt32.max, temperatureMilliKelvin: 0,
        mediaErrors: UInt64.max, selfTest: .unknown)!.record()
      var filled = 0
      while producer.push(filler) == .transferred(notifyPeer: false) { filled += 1 }
      var writer = BlockControlWriter(registration: registration(), ring: producer)
      let refused = writer.drain(budget: 2)
      XCTAssertEqual(filled, 64)

      // Make room for exactly one record: registration wins over health.
      var popped = RingRecord()
      if case .transferred = consumer.pop(into: &popped) {} else { XCTFail("the filler did not pop") }
      XCTAssertTrue(writer.reportHealth(health(1)))
      let one = writer.drain(budget: 2)
      var first: BlockControlRecord?
      for _ in 0..<64 {
        if case .transferred = consumer.pop(into: &popped) { first = BlockControlRecord(record: popped) }
      }
      return (refused, one, first, writer.hasPendingWork)
    }
    XCTAssertEqual(outcome.0, BlockControlWriteDrain(count: 0, notifyPeer: false, stop: .capacity))
    XCTAssertEqual(outcome.1, BlockControlWriteDrain(count: 1, notifyPeer: false, stop: .capacity))
    if case .registration(let shape)? = outcome.2 {
      XCTAssertEqual(shape, registration())
    } else {
      XCTFail("the retried first control record was not the registration")
    }
    XCTAssertTrue(outcome.3)
  }

  func testWrongEndpointAndCorruptedPeerCursorAreTerminal() {
    let wrong = withControlRing { mapping, _ in
      guard let consumer = mapping.endpoint(completion: false, producer: false)
      else { fatalError("fresh control ring endpoint did not attach") }
      var writer = BlockControlWriter(registration: registration(), ring: consumer)
      let first = writer.drain(budget: 1)
      let second = writer.drain(budget: 1)
      return (first, second, writer.isFailed)
    }
    XCTAssertEqual(wrong.0.stop, .wrongSide)
    XCTAssertEqual(wrong.1, wrong.0)
    XCTAssertTrue(wrong.2)

    let corrupted = withControlRing { mapping, memory in
      guard let producer = mapping.endpoint(completion: false, producer: true)
      else { fatalError("fresh control ring endpoint did not attach") }
      var writer = BlockControlWriter(registration: registration(), ring: producer)
      let words = memory.baseAddress!.assumingMemoryBound(to: Atomic<UInt32>.self)
      words[Int(RingFormat.requestConsumer / 4)].store(1, ordering: .releasing)
      let outcome = writer.drain(budget: 1)
      return (outcome, writer.isFailed)
    }
    XCTAssertEqual(corrupted.0.stop, .invalidPeer)
    XCTAssertTrue(corrupted.1)
  }
}
