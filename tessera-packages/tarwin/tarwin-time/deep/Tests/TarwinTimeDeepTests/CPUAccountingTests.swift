import TarwinTime
import TarwinTimeDeep
import XCTest

final class DeepCPUAccountingTests: XCTestCase {
  private func withQueue<Result>(
    domain: TimerDomain, binding: TimerClockBinding,
    _ body: (inout OneShotTimers) throws -> Result
  ) throws -> Result {
    var slots = Array(repeating: TimerSlot(), count: 4)
    return try slots.withUnsafeMutableBufferPointer { storage in
      guard var queue = OneShotTimers(
        storage: storage, identity: 91, domain: domain, wakesSystem: false,
        clockBinding: binding)
      else {
        XCTFail("CPU timer queue refused valid storage")
        throw XCTSkip("queue construction failed")
      }
      return try body(&queue)
    }
  }

  func testThreadCPUCheckpointUsesOneConsumerAndRoundsUp() throws {
    try withQueue(domain: .threadCpu, binding: .thread(55)) { queue in
      let now = SystemTime(monotonic: 1_000, boot: 2_000, utc: nil)
      let sampled = now.withCPUTime(thread: 100)
      XCTAssertNotNil(
        queue.arm(deadline: 301, at: sampled, tolerance: .strict, cookie: 1))

      XCTAssertEqual(
        deepThreadCPUAccountingPublication(queue: queue, consumedCPUTime: 100, at: now),
        .windowEnd(1_201))
      XCTAssertEqual(
        deepThreadCPUAccountingPublication(queue: queue, consumedCPUTime: nil, at: now),
        .unavailable)
    }
  }

  func testProcessCPUCheckpointUsesTheSnapshottedConsumerCount() throws {
    try withQueue(domain: .processCpu, binding: .process(77)) { queue in
      let now = SystemTime(monotonic: 1_000, boot: 2_000, utc: nil)
      let sampled = now.withCPUTime(process: 700)
      XCTAssertNotNil(
        queue.arm(deadline: 901, at: sampled, tolerance: .strict, cookie: 1))

      XCTAssertEqual(
        deepProcessCPUAccountingPublication(
          queue: queue,
          sample: ProcessCPUAccountingSample(nanoseconds: 700, activeConsumers: 4),
          at: now),
        .windowEnd(1_051))
      XCTAssertEqual(
        deepProcessCPUAccountingPublication(
          queue: queue,
          sample: ProcessCPUAccountingSample(nanoseconds: 700, activeConsumers: 0),
          at: now),
        .none)
      XCTAssertEqual(
        deepProcessCPUAccountingPublication(queue: queue, sample: nil, at: now),
        .unavailable)
    }
  }

  func testEmptyQueuePublishesNoWakeEvenWhenAccountingEvidenceIsMissing() throws {
    try withQueue(domain: .threadCpu, binding: .thread(55)) { queue in
      let now = SystemTime(monotonic: 1_000, boot: 2_000, utc: nil)
      XCTAssertEqual(
        deepThreadCPUAccountingPublication(queue: queue, consumedCPUTime: nil, at: now),
        .none)
    }
  }

  func testWrongClockDomainIsUnavailableRatherThanSilentlyWithdrawn() throws {
    try withQueue(domain: .monotonic, binding: .system) { queue in
      let now = SystemTime(monotonic: 1_000, boot: 2_000, utc: nil)
      XCTAssertNotNil(queue.arm(deadline: 300, at: now, tolerance: .strict, cookie: 1))
      XCTAssertEqual(
        deepThreadCPUAccountingPublication(queue: queue, consumedCPUTime: 100, at: now),
        .unavailable)
    }
  }

  func testPublicationHelpersWriteThroughTheLanesRegisteredSource() throws {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 4)
    var bootSlots = Array(repeating: TimerSlot(), count: 4)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 4)
    var cpuSlots = Array(repeating: TimerSlot(), count: 4)
    try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          try cpuSlots.withUnsafeMutableBufferPointer { cpuStorage in
            guard var lane = DeepTimerLane(
              monotonicStorage: monotonicStorage, bootStorage: bootStorage,
              centerStorage: centerStorage,
              identities: DeepTimerLaneIdentities(monotonicQueue: 1, bootQueue: 2, center: 3)!,
              wakesSystem: false),
              var queue = OneShotTimers(
                storage: cpuStorage, identity: 4, domain: .threadCpu,
                wakesSystem: false, clockBinding: .thread(55))
            else {
              XCTFail("composition refused valid storage")
              return
            }
            let source = try XCTUnwrap(lane.registerDeadlineSource(token: 40, domain: .monotonic))
            let now = SystemTime(monotonic: 1_000, boot: 2_000, utc: nil)
            XCTAssertNotNil(
              queue.arm(
                deadline: 300, at: now.withCPUTime(thread: 100), tolerance: .strict,
                cookie: 1))
            XCTAssertTrue(
              deepPublishThreadCPUAccounting(
                lane: &lane, source: source, queue: queue, consumedCPUTime: 100, at: now))
            XCTAssertEqual(
              lane.nextDeadline(at: now),
              DeepNextDeadline(
                source: source, domain: .monotonic, windowEnd: 1_200,
                boot: 2_200, due: false))

            let wrongDomain = try XCTUnwrap(lane.registerDeadlineSource(token: 41, domain: .boot))
            XCTAssertFalse(
              deepPublishThreadCPUAccounting(
                lane: &lane, source: wrongDomain, queue: queue, consumedCPUTime: 100, at: now))
            XCTAssertFalse(
              deepPublishProcessCPUAccounting(
                lane: &lane, source: wrongDomain, queue: queue,
                sample: ProcessCPUAccountingSample(nanoseconds: 100, activeConsumers: 1),
                at: now))
            XCTAssertEqual(
              lane.nextDeadline(at: now),
              DeepNextDeadline(
                source: source, domain: .monotonic, windowEnd: 1_200,
                boot: 2_200, due: false))
          }
        }
      }
    }
  }
}
