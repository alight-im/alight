import Synchronization
import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import XCTest

@testable import TarwinBlock

/// Behavioral evidence for the kernel side of the driver control ring. The
/// tests use a real Appendix A.4 mapping rather than a direct call-only model
/// so ordering, bounded consumption, producer notification evidence and
/// cursor failure are exercised together.
final class BlockControlSessionTests: XCTestCase {
  private func registration(queues: UInt32 = 2, depth: UInt32 = 8) -> BlockDeviceRegistration {
    let limits = BlockLimits(
      capacity: 4096, blockBytes: 4096, maxVectors: 8, flush: true, fua: true,
      discard: true, zero: true, readOnly: false,
      physicalBlockBytes: 4096, optimalTransferBlocks: 16, writeCache: .writeBack)!
    return BlockDeviceRegistration(limits: limits, queueCount: queues, queueDepth: depth)!
  }

  private func health(_ generation: UInt64) -> BlockDeviceHealth {
    BlockDeviceHealth(
      generation: generation, wearMilliPercent: 100, temperatureMilliKelvin: 300_000,
      mediaErrors: 0, selfTest: .passed)!
  }

  private func withControl<R>(
    capacity: Int = 8, _ body: (inout BlockDeviceControl) -> R
  ) -> R {
    var slotStorage = (0..<capacity).map { _ in BlockDeviceControlSlot() }
    var bucketStorage = [Int32](repeating: -1, count: capacity)
    return slotStorage.withUnsafeMutableBufferPointer { slots in
      bucketStorage.withUnsafeMutableBufferPointer { buckets in
        var control = BlockDeviceControl(slots: slots, buckets: buckets)!
        return body(&control)
      }
    }
  }

  private func withControlRing<R>(
    _ body: (inout RingEndpoint, inout RingEndpoint, UnsafeMutableRawBufferPointer) -> R
  ) -> R {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { memory.deallocate() }
    guard let mapping = IoRingMapping(initializing: memory, count: 64, stride: 64),
      var writer = mapping.endpoint(completion: false, producer: true),
      var reader = mapping.endpoint(completion: false, producer: false)
    else {
      XCTFail("fresh control ring did not attach")
      fatalError("unreachable")
    }
    return body(&writer, &reader, memory)
  }

  func testInitialRegistrationThenHealthFlowThroughRealControlRing() {
    let shape = registration()
    let outcome = withControl { control in
      withControlRing { writer, reader, _ in
        var session = BlockControlSession(device: 10, driver: 20, role: .initial)!
        XCTAssertEqual(writer.push(shape.record()), .transferred(notifyPeer: false))
        XCTAssertEqual(writer.push(health(1).record()), .transferred(notifyPeer: false))
        var events: [BlockControlSessionEvent] = []
        let drain = session.drain(ring: &reader, control: &control, budget: 4) { events.append($0) }
        return (drain, events, control.registration(for: 10), control.health(for: 10))
      }
    }
    XCTAssertEqual(outcome.0, BlockControlDrain(count: 2, notifyPeer: false, stop: .idle))
    XCTAssertEqual(outcome.1, [.registered(shape), .health(health(1))])
    XCTAssertEqual(outcome.2, shape)
    XCTAssertEqual(outcome.3, health(1))
  }

  func testReplacementSessionRejectsChangedShapeThenAdmitsExactShape() {
    let exact = registration()
    let outcome = withControl { control in
      _ = control.register(device: 10, driver: 20, registration: exact)
      return withControlRing { writer, reader, _ in
        var session = BlockControlSession(device: 10, driver: 21, role: .replacement)!
        _ = writer.push(registration(queues: 1).record())
        _ = writer.push(exact.record())
        _ = writer.push(health(1).record())
        var events: [BlockControlSessionEvent] = []
        let drain = session.drain(ring: &reader, control: &control, budget: 8) { events.append($0) }
        return (drain.stop, events, control.driver(for: 10), control.registration(for: 10))
      }
    }
    XCTAssertEqual(outcome.0, .idle)
    XCTAssertEqual(
      outcome.1,
      [.rejected(.registrationChanged), .replaced(exact), .health(health(1))])
    XCTAssertEqual(outcome.2, 21)
    XCTAssertEqual(outcome.3, exact)
  }

  func testOrderingViolationsAreConsumedWithoutChangingAdmittedState() {
    let shape = registration()
    let outcome = withControl { control in
      withControlRing { writer, reader, _ in
        var session = BlockControlSession(device: 10, driver: 20, role: .initial)!
        _ = writer.push(health(1).record())
        _ = writer.push(shape.record())
        _ = writer.push(shape.record())
        _ = writer.push(health(2).record())
        var events: [BlockControlSessionEvent] = []
        _ = session.drain(ring: &reader, control: &control, budget: 8) { events.append($0) }
        return (events, control.health(for: 10))
      }
    }
    XCTAssertEqual(
      outcome.0,
      [
        .protocolViolation(.healthBeforeRegistration), .registered(shape),
        .protocolViolation(.duplicateRegistration), .health(health(2)),
      ])
    XCTAssertEqual(outcome.1, health(2))
  }

  func testMalformedAndStaleRecordsDoNotPoisonLaterValidRecords() {
    let shape = registration()
    let outcome = withControl { control in
      withControlRing { writer, reader, _ in
        var session = BlockControlSession(device: 10, driver: 20, role: .initial)!
        var malformed = shape.record()
        malformed.words[1] = 1 << 31
        _ = writer.push(malformed)
        _ = writer.push(shape.record())
        _ = writer.push(health(2).record())
        _ = writer.push(health(1).record())
        _ = writer.push(health(3).record())
        var events: [BlockControlSessionEvent] = []
        _ = session.drain(ring: &reader, control: &control, budget: 8) { events.append($0) }
        return (events, control.health(for: 10)?.generation)
      }
    }
    XCTAssertEqual(
      outcome.0,
      [
        .rejected(.malformedRecord), .registered(shape), .health(health(2)),
        .rejected(.staleHealth), .health(health(3)),
      ])
    XCTAssertEqual(outcome.1, 3)
  }

  func testDrainBudgetLeavesUnconsumedRecordsInRingOrder() {
    let shape = registration()
    let outcome = withControl { control in
      withControlRing { writer, reader, _ in
        var session = BlockControlSession(device: 10, driver: 20, role: .initial)!
        _ = writer.push(shape.record())
        _ = writer.push(health(1).record())
        var first: [BlockControlSessionEvent] = []
        var second: [BlockControlSessionEvent] = []
        let one = session.drain(ring: &reader, control: &control, budget: 1) { first.append($0) }
        let two = session.drain(ring: &reader, control: &control, budget: 4) { second.append($0) }
        return (one, two, first, second)
      }
    }
    XCTAssertEqual(outcome.0, BlockControlDrain(count: 1, notifyPeer: false, stop: .budget))
    XCTAssertEqual(outcome.1, BlockControlDrain(count: 1, notifyPeer: false, stop: .idle))
    XCTAssertEqual(outcome.2, [.registered(shape)])
    XCTAssertEqual(outcome.3, [.health(health(1))])
  }

  func testConsumptionOfAFullRingCarriesProducerNotificationEvidence() {
    let outcome = withControl { control in
      withControlRing { writer, reader, _ in
        var session = BlockControlSession(device: 10, driver: 20, role: .initial)!
        _ = writer.push(registration().record())
        for generation in 1...63 { _ = writer.push(health(UInt64(generation)).record()) }
        // The next producer attempt finds the ring full and arms the A.4
        // producer-idle flag. The first consumed record must report that the
        // producer may be notified; no record is consumed by that attempt.
        let full = writer.push(health(64).record())
        var events = 0
        let drain = session.drain(ring: &reader, control: &control, budget: 1) { _ in events += 1 }
        return (full, drain, events)
      }
    }
    XCTAssertEqual(outcome.0, .wait)
    XCTAssertEqual(outcome.1, BlockControlDrain(count: 1, notifyPeer: true, stop: .budget))
    XCTAssertEqual(outcome.2, 1)
  }

  func testCorruptedProducerCursorIsTerminalRingEvidence() {
    let outcome = withControl { control in
      withControlRing { writer, reader, memory in
        var session = BlockControlSession(device: 10, driver: 20, role: .initial)!
        _ = writer.push(registration().record())
        // Request-ring producer cursor: a 65-entry advance on a 64-entry
        // ring violates A.4 regardless of the consumer position.
        let words = memory.baseAddress!.assumingMemoryBound(to: Atomic<UInt32>.self)
        words[Int(RingFormat.requestProducer / 4)].store(65, ordering: .releasing)
        var events: [BlockControlSessionEvent] = []
        let drain = session.drain(ring: &reader, control: &control, budget: 4) { events.append($0) }
        return (drain, events.isEmpty, control.registration(for: 10) == nil)
      }
    }
    XCTAssertEqual(outcome.0, BlockControlDrain(count: 0, notifyPeer: false, stop: .invalidPeer))
    XCTAssertTrue(outcome.1)
    XCTAssertTrue(outcome.2)
  }

  func testWrongEndpointSideIsReportedWithoutConsuming() {
    let outcome = withControl { control in
      withControlRing { writer, _, _ in
        var session = BlockControlSession(device: 10, driver: 20, role: .initial)!
        var events: [BlockControlSessionEvent] = []
        let drain = session.drain(ring: &writer, control: &control, budget: 1) { events.append($0) }
        return (drain, events.isEmpty, control.registration(for: 10) == nil)
      }
    }
    XCTAssertEqual(outcome.0, BlockControlDrain(count: 0, notifyPeer: false, stop: .wrongSide))
    XCTAssertTrue(outcome.1)
    XCTAssertTrue(outcome.2)
  }
}
