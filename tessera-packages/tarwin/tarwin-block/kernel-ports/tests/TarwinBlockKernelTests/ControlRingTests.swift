import Synchronization
import TarwinBlock
import TarwinBlockKernel
import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import XCTest

final class BlockKernelControlRingTests: XCTestCase {
  private func registration(queues: UInt32 = 2) -> BlockDeviceRegistration {
    let limits = BlockLimits(
      capacity: 4096, blockBytes: 4096, maxVectors: 8, flush: true, fua: true,
      discard: true, zero: true, readOnly: false,
      physicalBlockBytes: 4096, optimalTransferBlocks: 16, writeCache: .writeBack)!
    return BlockDeviceRegistration(limits: limits, queueCount: queues, queueDepth: 8)!
  }

  private func health(_ generation: UInt64) -> BlockDeviceHealth {
    BlockDeviceHealth(
      generation: generation, wearMilliPercent: 100, temperatureMilliKelvin: 300_000,
      mediaErrors: 0, selfTest: .passed)!
  }

  private func withControl<R>(_ body: (inout BlockDeviceControl) -> R) -> R {
    var slotStorage = (0..<8).map { _ in BlockDeviceControlSlot() }
    var bucketStorage = [Int32](repeating: -1, count: 8)
    return slotStorage.withUnsafeMutableBufferPointer { slots in
      bucketStorage.withUnsafeMutableBufferPointer { buckets in
        var control = BlockDeviceControl(slots: slots, buckets: buckets)!
        return body(&control)
      }
    }
  }

  private func withRing<R>(
    _ body: (inout RingEndpoint, IoRingMapping, UnsafeMutableRawBufferPointer) -> R
  ) -> R {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { memory.deallocate() }
    let mapping = IoRingMapping(initializing: memory, count: 64, stride: 64)!
    var writer = mapping.endpoint(completion: false, producer: true)!
    return body(&writer, mapping, memory)
  }

  func testBoundControlRingAdmitsRegistrationAndHealthInOrder() {
    let shape = registration()
    let outcome = withControl { control in
      withRing { writer, mapping, _ in
        var bound = BlockKernelControlRing(
          device: 10, driver: 20, role: .initial, mapping: mapping)!
        XCTAssertFalse(bound.isRegistered)
        XCTAssertFalse(bound.isBusy)
        bound.setBusy(true)
        XCTAssertTrue(bound.isBusy)
        XCTAssertEqual(writer.push(shape.record()), .transferred(notifyPeer: false))
        XCTAssertEqual(writer.push(health(1).record()), .transferred(notifyPeer: false))
        var events: [BlockControlSessionEvent] = []
        let drain = bound.drain(control: &control, budget: 4) { events.append($0) }
        return (drain, events, bound.isRegistered, control.registration(for: 10), control.health(for: 10))
      }
    }
    XCTAssertEqual(outcome.0, BlockControlDrain(count: 2, notifyPeer: false, stop: .idle))
    XCTAssertEqual(outcome.1, [.registered(shape), .health(health(1))])
    XCTAssertTrue(outcome.2)
    XCTAssertEqual(outcome.3, shape)
    XCTAssertEqual(outcome.4, health(1))
  }

  func testBoundControlRingBudgetPreservesRingOrderAcrossTurns() {
    let shape = registration()
    let outcome = withControl { control in
      withRing { writer, mapping, _ in
        var bound = BlockKernelControlRing(
          device: 10, driver: 20, role: .initial, mapping: mapping)!
        _ = writer.push(shape.record())
        _ = writer.push(health(1).record())
        var first: [BlockControlSessionEvent] = []
        var second: [BlockControlSessionEvent] = []
        let one = bound.drain(control: &control, budget: 1) { first.append($0) }
        let two = bound.drain(control: &control, budget: 4) { second.append($0) }
        return (one, two, first, second)
      }
    }
    XCTAssertEqual(outcome.0, BlockControlDrain(count: 1, notifyPeer: false, stop: .budget))
    XCTAssertEqual(outcome.1, BlockControlDrain(count: 1, notifyPeer: false, stop: .idle))
    XCTAssertEqual(outcome.2, [.registered(shape)])
    XCTAssertEqual(outcome.3, [.health(health(1))])
  }

  func testBoundControlRingReportsCorruptedProducerCursorWithoutAdmission() {
    let outcome = withControl { control in
      withRing { writer, mapping, memory in
        var bound = BlockKernelControlRing(
          device: 10, driver: 20, role: .initial, mapping: mapping)!
        _ = writer.push(registration().record())
        let words = memory.baseAddress!.assumingMemoryBound(to: Atomic<UInt32>.self)
        words[Int(RingFormat.requestProducer / 4)].store(65, ordering: .releasing)
        var events: [BlockControlSessionEvent] = []
        let drain = bound.drain(control: &control, budget: 4) { events.append($0) }
        return (drain, events.isEmpty, control.registration(for: 10) == nil, bound.isRegistered)
      }
    }
    XCTAssertEqual(outcome.0, BlockControlDrain(count: 0, notifyPeer: false, stop: .invalidPeer))
    XCTAssertTrue(outcome.1)
    XCTAssertTrue(outcome.2)
    XCTAssertFalse(outcome.3)
  }
}
