import Synchronization
import TarwinBlock
import TarwinBlockKernel
import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Behavioral and scale evidence for the fixed multi-driver control fanout.
/// These are host compositions over real A.4 ring memory; they do not boot a
/// kernel or authenticate a DeviceKit family connection.
final class BlockKernelControlFanoutTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func registration(queues: UInt32 = 1) -> BlockDeviceRegistration {
    let limits = BlockLimits(
      capacity: 4096, blockBytes: 4096, maxVectors: 8, flush: true, fua: true,
      discard: true, zero: true, readOnly: false, physicalBlockBytes: 4096,
      optimalTransferBlocks: 16, writeCache: .writeBack)!
    return BlockDeviceRegistration(limits: limits, queueCount: queues, queueDepth: 8)!
  }

  private func health(_ generation: UInt64) -> BlockDeviceHealth {
    BlockDeviceHealth(
      generation: generation, wearMilliPercent: 100, temperatureMilliKelvin: 300_000,
      mediaErrors: 0, selfTest: .passed)!
  }

  private func withFanout<R>(
    capacity: Int,
    _ body: (
      inout BlockKernelControlFanout, inout BlockDeviceControl, [IoRingMapping],
      [UnsafeMutableRawBufferPointer]
    ) -> R
  ) -> R {
    var controlSlots = (0..<max(8, capacity)).map { _ in BlockDeviceControlSlot() }
    var controlBuckets = [Int32](repeating: -1, count: max(8, capacity))
    var fanoutSlots = (0..<capacity).map { _ in BlockKernelControlSlot() }
    var fanoutBuckets = [Int32](repeating: -1, count: capacity)
    let connections = UnsafeMutableBufferPointer<BlockKernelControlRing>.allocate(
      capacity: capacity)
    var memories: [UnsafeMutableRawBufferPointer] = []
    var mappings: [IoRingMapping] = []
    for _ in 0..<capacity {
      let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
      memories.append(memory)
      mappings.append(IoRingMapping(initializing: memory, count: 64, stride: 64)!)
    }
    defer {
      for memory in memories { memory.deallocate() }
      connections.deallocate()
    }
    return controlSlots.withUnsafeMutableBufferPointer { controlSlotStorage in
      controlBuckets.withUnsafeMutableBufferPointer { controlBucketStorage in
        fanoutSlots.withUnsafeMutableBufferPointer { fanoutSlotStorage in
          fanoutBuckets.withUnsafeMutableBufferPointer { fanoutBucketStorage in
            var control = BlockDeviceControl(
              slots: controlSlotStorage, buckets: controlBucketStorage)!
            var fanout = BlockKernelControlFanout(
              slots: fanoutSlotStorage, buckets: fanoutBucketStorage,
              connections: connections)!
            return body(&fanout, &control, mappings, memories)
          }
        }
      }
    }
  }

  /// Publish one initial batch on a fresh ring. A.4 endpoint ownership is
  /// cursor state, so tests that publish again after a drain must retain the
  /// same writer endpoint instead of constructing a second owner.
  private func pushInitial(
    _ mapping: IoRingMapping, _ records: [RingRecord]
  ) {
    var writer = mapping.endpoint(completion: false, producer: true)!
    for record in records {
      XCTAssertEqual(writer.push(record), .transferred(notifyPeer: false))
    }
  }

  func testFanoutAdmitsIndependentDriversWithExactEventIdentity() {
    let shape = registration()
    let outcome = withFanout(capacity: 2) { fanout, control, mappings, _ in
      XCTAssertNil(fanout.attach(device: 10, driver: 20, role: .initial, mapping: mappings[0]))
      XCTAssertNil(fanout.attach(device: 11, driver: 21, role: .initial, mapping: mappings[1]))
      pushInitial(mappings[0], [shape.record(), health(1).record()])
      pushInitial(mappings[1], [shape.record(), health(7).record()])
      var events: [BlockKernelControlFanoutEvent] = []
      let drain = fanout.drain(
        control: &control, laneBudget: 2, perLaneBudget: 4, operationBudget: 8
      ) { events.append($0) }
      return (
        drain, events, control.registration(for: 10), control.health(for: 10),
        control.registration(for: 11), control.health(for: 11), fanout.registeredCount
      )
    }
    XCTAssertEqual(
      outcome.0,
      BlockKernelControlFanoutDrain(
        count: 4, lanesVisited: 2, endpointFaults: 0, registeredAdmissions: 2,
        stop: .turnComplete))
    XCTAssertEqual(
      outcome.1,
      [
        BlockKernelControlFanoutEvent(device: 10, driver: 20, event: .registered(shape)),
        BlockKernelControlFanoutEvent(device: 10, driver: 20, event: .health(health(1))),
        BlockKernelControlFanoutEvent(device: 11, driver: 21, event: .registered(shape)),
        BlockKernelControlFanoutEvent(device: 11, driver: 21, event: .health(health(7))),
      ])
    XCTAssertEqual(outcome.2, shape)
    XCTAssertEqual(outcome.3, health(1))
    XCTAssertEqual(outcome.4, shape)
    XCTAssertEqual(outcome.5, health(7))
    XCTAssertEqual(outcome.6, 2)
  }

  func testPersistentRoundRobinPreservesFairnessAcrossBoundedTurns() {
    let shape = registration()
    let outcome = withFanout(capacity: 2) { fanout, control, mappings, _ in
      XCTAssertNil(fanout.attach(device: 10, driver: 20, role: .initial, mapping: mappings[0]))
      XCTAssertNil(fanout.attach(device: 11, driver: 21, role: .initial, mapping: mappings[1]))
      pushInitial(mappings[0], [shape.record()])
      pushInitial(mappings[1], [shape.record()])
      var firstDrivers: [UInt64] = []
      var secondDrivers: [UInt64] = []
      let first = fanout.drain(
        control: &control, laneBudget: 1, perLaneBudget: 1, operationBudget: 4,
        events: { firstDrivers.append($0.driver) })
      let second = fanout.drain(
        control: &control, laneBudget: 1, perLaneBudget: 1, operationBudget: 4,
        events: { secondDrivers.append($0.driver) })
      return (first, second, firstDrivers, secondDrivers)
    }
    XCTAssertEqual(outcome.0.stop, .laneBudget)
    XCTAssertEqual(outcome.1.stop, .laneBudget)
    XCTAssertEqual(outcome.2, [20])
    XCTAssertEqual(outcome.3, [21])
  }

  func testProducerWakeEvidenceCarriesTheExactDriverIdentity() {
    let shape = registration()
    let outcome = withFanout(capacity: 2) { fanout, control, mappings, _ in
      XCTAssertNil(fanout.attach(device: 10, driver: 20, role: .initial, mapping: mappings[0]))
      XCTAssertNil(fanout.attach(device: 11, driver: 21, role: .initial, mapping: mappings[1]))
      var records = [shape.record()]
      for generation: UInt64 in 1...63 { records.append(health(generation).record()) }
      var writer0 = mappings[0].endpoint(completion: false, producer: true)!
      for record in records {
        XCTAssertEqual(writer0.push(record), .transferred(notifyPeer: false))
      }
      XCTAssertEqual(writer0.push(health(64).record()), .wait)
      pushInitial(mappings[1], [shape.record()])

      var notified: [UInt64] = []
      let drain = fanout.drain(
        control: &control, laneBudget: 2, perLaneBudget: 1, operationBudget: 2,
        notify: { notified.append($0) })
      return (drain, notified, control.registration(for: 10), control.registration(for: 11))
    }
    XCTAssertEqual(outcome.0.count, 2)
    XCTAssertEqual(outcome.1, [20])
    XCTAssertEqual(outcome.2, shape)
    XCTAssertEqual(outcome.3, shape)
  }

  func testEndpointFaultOfOneDriverDoesNotStopAnIndependentDriver() {
    let shape = registration()
    let outcome = withFanout(capacity: 2) { fanout, control, mappings, memories in
      XCTAssertNil(fanout.attach(device: 10, driver: 20, role: .initial, mapping: mappings[0]))
      XCTAssertNil(fanout.attach(device: 11, driver: 21, role: .initial, mapping: mappings[1]))
      pushInitial(mappings[0], [shape.record()])
      var writer1 = mappings[1].endpoint(completion: false, producer: true)!
      XCTAssertEqual(writer1.push(shape.record()), .transferred(notifyPeer: false))
      let admission = fanout.drain(
        control: &control, laneBudget: 2, perLaneBudget: 1, operationBudget: 2)
      XCTAssertEqual(admission.count, 2)
      XCTAssertEqual(admission.registeredAdmissions, 2)

      // A cursor jump of exactly ring capacity can be the valid full-ring
      // state after one record has been consumed. Jumping capacity plus one
      // is the Appendix A.4 violation this conviction must prove.
      let words = memories[0].baseAddress!.assumingMemoryBound(to: Atomic<UInt32>.self)
      words[Int(RingFormat.requestProducer / 4)].store(66, ordering: .releasing)
      XCTAssertEqual(writer1.push(health(9).record()), .transferred(notifyPeer: false))
      var events: [BlockKernelControlFanoutEvent] = []
      var faults: [BlockKernelControlFanoutFault] = []
      let drain = fanout.drain(
        control: &control, laneBudget: 2, perLaneBudget: 2, operationBudget: 4,
        events: { events.append($0) }, faults: { faults.append($0) })
      return (
        drain, events, faults, control.registration(for: 10) == shape,
        control.health(for: 11) == health(9), fanout.count,
        fanout.contains(driver: 20), fanout.contains(driver: 21),
        fanout.registeredCount)
    }
    XCTAssertEqual(outcome.0.endpointFaults, 1)
    XCTAssertEqual(outcome.0.count, 1)
    XCTAssertEqual(outcome.0.lanesVisited, 2)
    XCTAssertEqual(outcome.1, [BlockKernelControlFanoutEvent(device: 11, driver: 21, event: .health(health(9)))])
    XCTAssertEqual(
      outcome.2,
      [BlockKernelControlFanoutFault(device: 10, driver: 20, stop: .invalidPeer)])
    XCTAssertTrue(outcome.3)
    XCTAssertTrue(outcome.4)
    XCTAssertEqual(outcome.5, 1)
    XCTAssertFalse(outcome.6)
    XCTAssertTrue(outcome.7)
    XCTAssertEqual(outcome.8, 1)
  }

  func testDetachIsExactAndReuseCannotRouteEvidenceToTheOldDriver() {
    let shape = registration()
    let outcome = withFanout(capacity: 3) { fanout, control, mappings, _ in
      XCTAssertNil(fanout.attach(device: 10, driver: 20, role: .initial, mapping: mappings[0]))
      XCTAssertTrue(fanout.contains(driver: 20))
      XCTAssertTrue(fanout.detach(driver: 20))
      XCTAssertFalse(fanout.contains(driver: 20))
      XCTAssertFalse(fanout.detach(driver: 20))
      XCTAssertNil(fanout.attach(device: 12, driver: 22, role: .initial, mapping: mappings[2]))
      pushInitial(mappings[2], [shape.record()])
      var events: [BlockKernelControlFanoutEvent] = []
      let drain = fanout.drain(
        control: &control, laneBudget: 2, perLaneBudget: 2, operationBudget: 4
      ) { events.append($0) }
      return (drain, events, control.registration(for: 12), fanout.count)
    }
    XCTAssertEqual(outcome.0.count, 1)
    XCTAssertEqual(outcome.1, [BlockKernelControlFanoutEvent(device: 12, driver: 22, event: .registered(shape))])
    XCTAssertEqual(outcome.2, shape)
    XCTAssertEqual(outcome.3, 1)
  }

  /// End-to-end control transport evidence with the production driver-side
  /// writer rather than records scripted directly into shared memory. The
  /// writer coalesces unpublished health, still publishes registration first,
  /// and the replacement instance boundary restarts health generations. Once
  /// replacement is admitted, the old connection remains authenticated as its
  /// own instance but no longer carries authority over device health.
  func testProductionControlWritersComposeInitialReplacementAndStaleInstanceRejection() {
    let shape = registration()
    withFanout(capacity: 2) { fanout, control, mappings, _ in
      XCTAssertNil(fanout.attach(device: 10, driver: 20, role: .initial, mapping: mappings[0]))
      XCTAssertNil(fanout.attach(device: 10, driver: 21, role: .replacement, mapping: mappings[1]))
      var initialWriter = BlockControlWriter(
        registration: shape, ring: mappings[0].endpoint(completion: false, producer: true)!)
      var replacementWriter = BlockControlWriter(
        registration: shape, ring: mappings[1].endpoint(completion: false, producer: true)!)

      // Two reports submitted before publication are current-state evidence,
      // not a queue of history: generation 1 is replaced while still private
      // to the writer, so only registration and generation 2 reach the ring.
      XCTAssertTrue(initialWriter.reportHealth(health(1)))
      XCTAssertTrue(initialWriter.reportHealth(health(2)))
      let initialWrite = initialWriter.drain(budget: 4)
      XCTAssertEqual(initialWrite.count, 2)
      XCTAssertEqual(initialWrite.stop, .idle)

      var initialEvents: [BlockKernelControlFanoutEvent] = []
      let initialAdmission = fanout.drain(
        control: &control, laneBudget: 1, perLaneBudget: 4, operationBudget: 4
      ) { initialEvents.append($0) }
      XCTAssertEqual(initialAdmission.count, 2)
      XCTAssertEqual(initialAdmission.registeredAdmissions, 1)
      XCTAssertEqual(
        initialEvents,
        [
          BlockKernelControlFanoutEvent(device: 10, driver: 20, event: .registered(shape)),
          BlockKernelControlFanoutEvent(device: 10, driver: 20, event: .health(health(2))),
        ])
      XCTAssertEqual(control.driver(for: 10), 20)
      XCTAssertEqual(control.health(for: 10), health(2))

      // A replacement instance authenticates its own generation sequence.
      // Generation 1 is therefore admissible even though the old instance had
      // already reached generation 2: the instance boundary, not the number,
      // orders the evidence.
      XCTAssertTrue(replacementWriter.reportHealth(health(1)))
      let replacementWrite = replacementWriter.drain(budget: 4)
      XCTAssertEqual(replacementWrite.count, 2)
      XCTAssertEqual(replacementWrite.stop, .idle)
      var replacementEvents: [BlockKernelControlFanoutEvent] = []
      let replacementAdmission = fanout.drain(
        control: &control, laneBudget: 1, perLaneBudget: 4, operationBudget: 4
      ) { replacementEvents.append($0) }
      XCTAssertEqual(replacementAdmission.count, 2)
      XCTAssertEqual(replacementAdmission.registeredAdmissions, 1)
      XCTAssertEqual(
        replacementEvents,
        [
          BlockKernelControlFanoutEvent(device: 10, driver: 21, event: .replaced(shape)),
          BlockKernelControlFanoutEvent(device: 10, driver: 21, event: .health(health(1))),
        ])
      XCTAssertEqual(control.driver(for: 10), 21)
      XCTAssertEqual(control.health(for: 10), health(1))
      XCTAssertEqual(fanout.registeredCount, 2)

      // The old connection may still exist while restart escalation finishes,
      // but its reports are consumed as exact wrong-driver evidence rather
      // than replacing the new instance's health or corrupting the directory.
      XCTAssertTrue(initialWriter.reportHealth(health(3)))
      XCTAssertEqual(initialWriter.drain(budget: 2).count, 1)
      var staleEvents: [BlockKernelControlFanoutEvent] = []
      let staleDrain = fanout.drain(
        control: &control, laneBudget: 1, perLaneBudget: 2, operationBudget: 2
      ) { staleEvents.append($0) }
      XCTAssertEqual(staleDrain.count, 1)
      XCTAssertEqual(
        staleEvents,
        [
          BlockKernelControlFanoutEvent(
            device: 10, driver: 20, event: .rejected(.wrongDriver))
        ])
      XCTAssertEqual(control.driver(for: 10), 21)
      XCTAssertEqual(control.health(for: 10), health(1))
    }
  }

  func testAttachmentRejectsZeroIdentityAndCorruptMappingBeforeInitializingStorage() {
    withFanout(capacity: 1) { fanout, _, mappings, memories in
      XCTAssertEqual(
        fanout.attach(device: 0, driver: 20, role: .initial, mapping: mappings[0]),
        .zeroIdentity)
      XCTAssertEqual(
        fanout.attach(device: 10, driver: 0, role: .initial, mapping: mappings[0]),
        .zeroIdentity)
      let words = memories[0].baseAddress!.assumingMemoryBound(to: Atomic<UInt32>.self)
      words[0].store(0, ordering: .releasing)
      XCTAssertEqual(
        fanout.attach(device: 10, driver: 20, role: .initial, mapping: mappings[0]),
        .invalidMapping)
      XCTAssertEqual(fanout.count, 0)
    }
  }

  func testAttachmentRejectsDuplicateDriverAndCapacityFailClosed() {
    withFanout(capacity: 1) { fanout, _, mappings, _ in
      XCTAssertNil(fanout.attach(device: 10, driver: 20, role: .initial, mapping: mappings[0]))
      XCTAssertEqual(
        fanout.attach(device: 11, driver: 20, role: .initial, mapping: mappings[0]),
        .duplicateDriver)
      XCTAssertEqual(
        fanout.attach(device: 11, driver: 21, role: .initial, mapping: mappings[0]),
        .capacity)
      XCTAssertTrue(fanout.didOverflow)
    }
  }

  private func idleDrainCost(connections capacity: Int, turns: Int) -> UInt64 {
    withFanout(capacity: capacity) { fanout, control, mappings, _ in
      for index in 0..<capacity {
        XCTAssertNil(
          fanout.attach(
            device: UInt64(index + 1) * 65_537, driver: UInt64(index + 1) * 131_071,
            role: .initial, mapping: mappings[index]))
      }
      var best = UInt64.max
      var evidence: UInt64 = 0
      for _ in 0..<5 {
        let start = Self.nanoseconds()
        for _ in 0..<turns {
          let drain = fanout.drain(
            control: &control, laneBudget: 4, perLaneBudget: 1, operationBudget: 4)
          evidence ^= UInt64(drain.lanesVisited)
        }
        best = min(best, Self.nanoseconds() - start)
      }
      if evidence == 0 { best &+= 1 }
      return best
    }
  }

  private func lookupCost(connections capacity: Int, lookups: Int) -> UInt64 {
    withFanout(capacity: capacity) { fanout, _, mappings, _ in
      for index in 0..<capacity {
        XCTAssertNil(
          fanout.attach(
            device: UInt64(index + 1) * 65_537, driver: UInt64(index + 1) * 131_071,
            role: .initial, mapping: mappings[index]))
      }
      var best = UInt64.max
      var evidence: UInt64 = 0
      for _ in 0..<5 {
        let start = Self.nanoseconds()
        for lookup in 0..<lookups {
          let driver = UInt64(lookup % capacity + 1) * 131_071
          if fanout.contains(driver: driver) { evidence ^= driver }
        }
        best = min(best, Self.nanoseconds() - start)
      }
      if evidence == 0 { best &+= 1 }
      return best
    }
  }

  private func attachDetachCost(connections capacity: Int, cycles: Int) -> UInt64 {
    withFanout(capacity: capacity) { fanout, _, mappings, _ in
      for index in 0..<(capacity - 1) {
        XCTAssertNil(
          fanout.attach(
            device: UInt64(index + 1) * 65_537, driver: UInt64(index + 1) * 131_071,
            role: .initial, mapping: mappings[index]))
      }
      let victim = UInt64(capacity) * 131_071
      let victimDevice = UInt64(capacity) * 65_537
      let victimMapping = capacity - 1
      var best = UInt64.max
      var failures = 0
      for _ in 0..<5 {
        let start = Self.nanoseconds()
        for _ in 0..<cycles {
          if fanout.attach(
            device: victimDevice, driver: victim, role: .initial,
            mapping: mappings[victimMapping]) != nil
          { failures += 1 }
          if !fanout.detach(driver: victim) { failures += 1 }
        }
        best = min(best, Self.nanoseconds() - start)
      }
      XCTAssertEqual(failures, 0)
      return best
    }
  }

  func testDriverLookupCostDoesNotScanUnrelatedConnections() {
    let lookups = 20_000
    let small = lookupCost(connections: 64, lookups: lookups)
    let large = lookupCost(connections: 1024, lookups: lookups)
    print(
      "block control fanout lookup: \(small / UInt64(lookups)) ns with 64 connections, "
        + "\(large / UInt64(lookups)) ns with 1,024")
    XCTAssertLessThanOrEqual(large, small * 4)
  }

  func testAttachDetachCostDoesNotScanUnrelatedConnections() {
    let cycles = 10_000
    let small = attachDetachCost(connections: 64, cycles: cycles)
    let large = attachDetachCost(connections: 1024, cycles: cycles)
    print(
      "block control fanout attach/detach: \(small / UInt64(cycles)) ns with 64 connections, "
        + "\(large / UInt64(cycles)) ns with 1,024")
    XCTAssertLessThanOrEqual(large, small * 4)
  }

  func testBoundedIdleDrainCostDoesNotScanUnvisitedConnections() {
    let turns = 20_000
    let small = idleDrainCost(connections: 64, turns: turns)
    let large = idleDrainCost(connections: 1024, turns: turns)
    print(
      "block control fanout bounded drain: \(small / UInt64(turns)) ns with 64 connections, "
        + "\(large / UInt64(turns)) ns with 1,024")
    XCTAssertLessThanOrEqual(large, small * 4)
  }
}
