import Foundation
import Synchronization
import XCTest

@testable import TarwinSyncAdvanced

private final class EdgeResultBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var result: Value?

  func store(_ value: Value) {
    lock.lock()
    result = value
    lock.unlock()
  }

  func load() -> Value? {
    lock.lock()
    defer { lock.unlock() }
    return result
  }
}

private final class EdgeQueueRig: @unchecked Sendable {
  let sleepers: UnsafeMutableBufferPointer<EdgeWaitSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let queue: UnsafeMutablePointer<KernelEdgeWaitQueue>

  init(capacity: Int) {
    sleepers = .allocate(capacity: capacity)
    for i in sleepers.indices { (sleepers.baseAddress! + i).initialize(to: EdgeWaitSleeper()) }
    head = .allocate(capacity: 1)
    tail = .allocate(capacity: 1)
    head.initialize(to: -1)
    tail.initialize(to: -1)
    queue = .allocate(capacity: 1)
    queue.initialize(to: KernelEdgeWaitQueue(sleepers: sleepers, head: head, tail: tail)!)
  }

  deinit {
    queue.deinitialize(count: 1)
    queue.deallocate()
    head.deallocate()
    tail.deallocate()
    sleepers.deallocate()
  }
}

final class EdgeWaitQueueTests: XCTestCase {
  private func ticket(_ result: EdgeWaitPrepareResult) -> EdgeWaitTicket? {
    if case .queued(let ticket) = result { return ticket }
    return nil
  }

  private func timedTicket(_ result: EdgeWaitTimedPrepareResult) -> EdgeWaitTicket? {
    if case .queued(let ticket) = result { return ticket }
    return nil
  }

  func testFalseTwiceQueuesAndWakeFreezesSnapshot() throws {
    let rig = EdgeQueueRig(capacity: 3)
    var samples = 0
    let first = try XCTUnwrap(
      ticket(rig.queue.pointee.prepare(thread: 11, context: 21, sample: {
        samples += 1
        return nil
      })))
    XCTAssertEqual(samples, 2, "admission samples before insertion and before commit")
    XCTAssertEqual(rig.queue.pointee.queuedCount(), 1)

    var wakes: [EdgeWake] = []
    XCTAssertEqual(rig.queue.pointee.wake(count: 1, snapshot: 0xA5) { wakes.append($0) }, 1)
    XCTAssertEqual(wakes.count, 1)
    XCTAssertEqual(wakes[0].ticket, first)
    XCTAssertEqual(wakes[0].thread, 11)
    XCTAssertEqual(wakes[0].context, 21)
    XCTAssertEqual(wakes[0].snapshot, 0xA5)
    XCTAssertEqual(rig.queue.pointee.wakeSnapshot(first), 0xA5)
    XCTAssertEqual(rig.queue.pointee.finish(first, as: .timeout), .alreadyWoken(0xA5))
    XCTAssertEqual(rig.queue.pointee.queuedCount(), 0)
    XCTAssertEqual(rig.queue.pointee.consumeWake(first), .consumed(0xA5))
    XCTAssertEqual(rig.queue.pointee.consumeWake(first), .alreadyConsumed)
    XCTAssertNil(rig.queue.pointee.wakeSnapshot(first))
  }

  func testFirstSatisfiedSampleNeverQueues() {
    let rig = EdgeQueueRig(capacity: 1)
    var samples = 0
    let result = rig.queue.pointee.prepare(thread: 1, context: 2, sample: {
      samples += 1
      return UInt64(77)
    })
    XCTAssertEqual(result, .satisfied(77))
    XCTAssertEqual(samples, 1)
    XCTAssertEqual(rig.queue.pointee.queuedCount(), 0)
  }

  func testSecondSatisfiedSampleRetractsWithoutAWakeEvent() throws {
    let rig = EdgeQueueRig(capacity: 1)
    var samples = 0
    let result = rig.queue.pointee.prepare(thread: 1, context: 2, sample: {
      samples += 1
      return samples == 1 ? nil : UInt64(88)
    })
    XCTAssertEqual(result, .satisfied(88))
    XCTAssertEqual(samples, 2)
    XCTAssertEqual(rig.queue.pointee.queuedCount(), 0)

    // Private retraction leaves the slot immediately reusable, and the next
    // use has a different ticket.
    let next = try XCTUnwrap(ticket(rig.queue.pointee.prepare(thread: 1, context: 2) { nil }))
    XCTAssertEqual(rig.queue.pointee.queuedCount(), 1)
    XCTAssertEqual(rig.queue.pointee.finish(next, as: .cancelled), .ended)
  }

  func testCancellationIsExactlyOnceAndStaleTicketsDoNotKillRearm() throws {
    let rig = EdgeQueueRig(capacity: 1)
    let first = try XCTUnwrap(ticket(rig.queue.pointee.prepare(thread: 1, context: 2) { nil }))
    XCTAssertEqual(rig.queue.pointee.finish(first, as: .cancelled), .ended)
    XCTAssertEqual(rig.queue.pointee.finish(first, as: .cancelled), .stale)

    let second = try XCTUnwrap(ticket(rig.queue.pointee.prepare(thread: 1, context: 2) { nil }))
    XCTAssertNotEqual(first, second)
    XCTAssertEqual(rig.queue.pointee.finish(first, as: .timeout), .stale)
    XCTAssertEqual(rig.queue.pointee.queuedCount(), 1)
    XCTAssertEqual(rig.queue.pointee.finish(second, as: .timeout), .ended)
    XCTAssertEqual(rig.queue.pointee.queuedCount(), 0)
  }

  func testFifoPartialWakeAndCountZero() throws {
    let rig = EdgeQueueRig(capacity: 3)
    var tickets: [EdgeWaitTicket] = []
    for i in 0..<3 {
      tickets.append(try XCTUnwrap(ticket(rig.queue.pointee.prepare(thread: UInt64(i + 1), context: 9) { nil })))
    }
    XCTAssertEqual(rig.queue.pointee.wake(count: 0) { _ in }, 0)
    XCTAssertEqual(rig.queue.pointee.queuedCount(), 3)
    var order: [UInt64] = []
    XCTAssertEqual(rig.queue.pointee.wake(count: 2, snapshot: 4) { order.append($0.thread) }, 2)
    XCTAssertEqual(order, [1, 2])
    XCTAssertEqual(rig.queue.pointee.queuedCount(), 1)
    XCTAssertEqual(rig.queue.pointee.finish(tickets[2], as: .cancelled), .ended)
    XCTAssertEqual(rig.queue.pointee.finish(tickets[0], as: .cancelled), .alreadyWoken(4))
  }

  func testMatchingWakeLeavesOtherBitsQueuedInOrder() throws {
    let rig = EdgeQueueRig(capacity: 4)
    let a = try XCTUnwrap(ticket(rig.queue.pointee.prepare(thread: 1, context: 1, selector: 0x1) { nil }))
    let b = try XCTUnwrap(ticket(rig.queue.pointee.prepare(thread: 2, context: 2, selector: 0x2) { nil }))
    let c = try XCTUnwrap(ticket(rig.queue.pointee.prepare(thread: 3, context: 3, selector: 0x3) { nil }))
    let d = try XCTUnwrap(ticket(rig.queue.pointee.prepare(thread: 4, context: 4, selector: 0x4) { nil }))

    var woken: [EdgeWake] = []
    XCTAssertEqual(
      rig.queue.pointee.wakeMatching(count: .max, bits: 0x1, snapshot: 0xF0) { woken.append($0) }, 2)
    XCTAssertEqual(woken.map(\.ticket), [a, c])
    XCTAssertEqual(woken.map(\.snapshot), [0xF0, 0xF0])
    XCTAssertEqual(rig.queue.pointee.queuedCount(), 2)
    XCTAssertNil(rig.queue.pointee.wakeSnapshot(b))
    XCTAssertNil(rig.queue.pointee.wakeSnapshot(d))

    var rest: [EdgeWaitTicket] = []
    XCTAssertEqual(rig.queue.pointee.wake(count: .max, snapshot: 9) { rest.append($0.ticket) }, 2)
    XCTAssertEqual(rest, [b, d])
  }

  func testWakeCompletionMustBeConsumedBeforeFixedSlotCanRearm() throws {
    let rig = EdgeQueueRig(capacity: 1)
    let first = try XCTUnwrap(ticket(rig.queue.pointee.prepare(thread: 1, context: 2) { nil }))
    var wakes: [EdgeWake] = []
    XCTAssertEqual(rig.queue.pointee.wake(count: 1, snapshot: 55) { wakes.append($0) }, 1)
    XCTAssertEqual(wakes.count, 1)

    // The wait is no longer queued, but its fixed storage still carries the
    // unconsumed completion. Capacity is therefore honestly full rather than
    // reusable underneath the woken owner.
    XCTAssertEqual(rig.queue.pointee.prepare(thread: 2, context: 3) { nil }, .full)
    XCTAssertEqual(rig.queue.pointee.consumeWake(first), .consumed(55))
    XCTAssertEqual(rig.queue.pointee.consumeWake(first), .alreadyConsumed)
    XCTAssertEqual(rig.queue.pointee.finish(first, as: .timeout), .stale)

    let second = try XCTUnwrap(ticket(rig.queue.pointee.prepare(thread: 2, context: 3) { nil }))
    XCTAssertNotEqual(second, first)
    XCTAssertEqual(rig.queue.pointee.consumeWake(first), .stale)
    XCTAssertEqual(rig.queue.pointee.finish(second, as: .cancelled), .ended)
  }

  func testConsumeWakeReportsQueuedAndEndedTicketsWithoutConsumingThem() throws {
    let rig = EdgeQueueRig(capacity: 1)
    let first = try XCTUnwrap(ticket(rig.queue.pointee.prepare(thread: 1, context: 2) { nil }))
    XCTAssertEqual(rig.queue.pointee.consumeWake(first), .notWoken)
    XCTAssertEqual(rig.queue.pointee.finish(first, as: .cancelled), .ended)
    XCTAssertEqual(rig.queue.pointee.consumeWake(first), .notWoken)

    let second = try XCTUnwrap(ticket(rig.queue.pointee.prepare(thread: 1, context: 2) { nil }))
    XCTAssertEqual(rig.queue.pointee.finish(second, as: .timeout), .ended)
  }

  func testCapacityAndInvalidArgumentsAreExact() throws {
    let rig = EdgeQueueRig(capacity: 1)
    XCTAssertEqual(rig.queue.pointee.prepare(thread: 0, context: 2) { nil }, .invalid)
    XCTAssertEqual(rig.queue.pointee.prepare(thread: 1, context: 0) { nil }, .invalid)
    _ = try XCTUnwrap(ticket(rig.queue.pointee.prepare(thread: 1, context: 2) { nil }))
    XCTAssertEqual(rig.queue.pointee.prepare(thread: 2, context: 2) { nil }, .full)
  }

  func testTimedAdmissionAlreadyExpiredNeverQueues() {
    let rig = EdgeQueueRig(capacity: 1)
    var samples = 0
    var clocks = 0
    let result = rig.queue.pointee.prepareTimed(
      thread: 1, context: 2, deadline: 10,
      now: {
        clocks += 1
        return 10
      },
      sample: {
        samples += 1
        return nil
      })
    XCTAssertEqual(result, .timeout)
    XCTAssertEqual(samples, 1)
    XCTAssertEqual(clocks, 1)
    XCTAssertEqual(rig.queue.pointee.queuedCount(), 0)
  }

  func testTimedAdmissionDeadlineDuringArmingRetractsPrivately() throws {
    let rig = EdgeQueueRig(capacity: 1)
    var clock: UInt64 = 8
    var clocks = 0
    let result = rig.queue.pointee.prepareTimed(
      thread: 1, context: 2, deadline: 10,
      now: {
        clocks += 1
        defer { clock = 10 }
        return clock
      },
      sample: { nil })
    XCTAssertEqual(result, .timeout)
    XCTAssertEqual(clocks, 2)
    XCTAssertEqual(rig.queue.pointee.queuedCount(), 0)

    // The private retraction did not consume the slot permanently or emit a
    // wake/ready edge; the same storage accepts a later independent wait.
    let ticket = try XCTUnwrap(timedTicket(rig.queue.pointee.prepareTimed(
      thread: 1, context: 2, deadline: .max, now: { 10 }, sample: { nil })))
    XCTAssertEqual(rig.queue.pointee.queuedCount(), 1)
    XCTAssertEqual(rig.queue.pointee.finish(ticket, as: .cancelled), .ended)
  }

  func testTimedAdmissionQueuedBeforeDeadlineThenTimeoutIsExactlyOnce() throws {
    let rig = EdgeQueueRig(capacity: 1)
    let ticket = try XCTUnwrap(timedTicket(rig.queue.pointee.prepareTimed(
      thread: 1, context: 2, deadline: 100, now: { 99 }, sample: { nil })))
    XCTAssertEqual(rig.queue.pointee.queuedCount(), 1)
    XCTAssertEqual(rig.queue.pointee.finish(ticket, as: .timeout), .ended)
    XCTAssertEqual(rig.queue.pointee.finish(ticket, as: .cancelled), .stale)
    XCTAssertEqual(rig.queue.pointee.wake(count: 1) { _ in XCTFail("timed-out waiter must not wake") }, 0)
  }

  func testSecondSatisfiedSampleWinsOverDeadlineInsideCommit() {
    let rig = EdgeQueueRig(capacity: 1)
    var samples = 0
    var clock: UInt64 = 8
    let result = rig.queue.pointee.prepareTimed(
      thread: 1, context: 2, deadline: 10,
      now: {
        defer { clock = 10 }
        return clock
      },
      sample: {
        samples += 1
        return samples == 1 ? nil : UInt64(0xC0)
      })
    XCTAssertEqual(result, .satisfied(0xC0))
    XCTAssertEqual(samples, 2)
    XCTAssertEqual(rig.queue.pointee.queuedCount(), 0)
  }

  /// Interrupt-safe admission masks exactly around the gate-serialized edge
  /// samples. The atomic edge cannot move outside the mask without reopening
  /// the same-CPU deadlock window.
  func testInterruptPrepareMasksAcrossBothEdgeSamples() throws {
    let rig = EdgeQueueRig(capacity: 1)
    var events: [String] = []
    let result = rig.queue.pointee.prepareInterrupts(
      thread: 1, context: 2,
      mask: {
        events.append("mask")
        return 71
      },
      restore: { events.append("restore:\($0)") },
      sample: {
        events.append("sample")
        return nil
      })
    let ticket = try XCTUnwrap(ticket(result))
    XCTAssertEqual(events, ["mask", "sample", "sample", "restore:71"])
    XCTAssertEqual(rig.queue.pointee.finish(ticket, as: .cancelled), .ended)
  }

  /// Timed interrupt admission keeps both clock samples and both condition
  /// samples in the same masked commit critical section.
  func testInterruptTimedPrepareMasksWholeCommitEdge() throws {
    let rig = EdgeQueueRig(capacity: 1)
    var events: [String] = []
    let result = rig.queue.pointee.prepareTimedInterrupts(
      thread: 1, context: 2, deadline: 100,
      mask: {
        events.append("mask")
        return 72
      },
      restore: { events.append("restore:\($0)") },
      now: {
        events.append("now")
        return 10
      },
      sample: {
        events.append("sample")
        return nil
      })
    let ticket = try XCTUnwrap(timedTicket(result))
    XCTAssertEqual(events, ["mask", "sample", "now", "sample", "now", "restore:72"])
    XCTAssertEqual(rig.queue.pointee.finish(ticket, as: .cancelled), .ended)
  }

  /// Every interrupt-safe queue operation uses the caller's exact token around
  /// its gate critical section, while the observable edge results remain those
  /// of the unmasked forms.
  func testInterruptWakeFinishConsumeAndSnapshotOrdering() throws {
    let rig = EdgeQueueRig(capacity: 2)
    let ticket = try XCTUnwrap(ticket(rig.queue.pointee.prepare(thread: 1, context: 2) { nil }))
    var events: [String] = []
    let woken = rig.queue.pointee.wakeInterrupts(
      count: 1, snapshot: 91,
      mask: {
        events.append("mask")
        return 73
      },
      restore: { events.append("restore:\($0)") }
    ) { wake in
      events.append("ready:\(wake.thread)")
    }
    XCTAssertEqual(woken, 1)
    XCTAssertEqual(events, ["mask", "ready:1", "restore:73"])

    events.removeAll()
    XCTAssertEqual(
      rig.queue.pointee.finishInterrupts(
        ticket, as: .timeout,
        mask: {
          events.append("mask")
          return 74
        },
        restore: { events.append("restore:\($0)") }),
      .alreadyWoken(91))
    XCTAssertEqual(events, ["mask", "restore:74"])

    events.removeAll()
    XCTAssertEqual(
      rig.queue.pointee.wakeSnapshotInterrupts(
        ticket,
        mask: {
          events.append("mask")
          return 75
        },
        restore: { events.append("restore:\($0)") }),
      91)
    XCTAssertEqual(events, ["mask", "restore:75"])

    events.removeAll()
    XCTAssertEqual(
      rig.queue.pointee.consumeWakeInterrupts(
        ticket,
        mask: {
          events.append("mask")
          return 76
        },
        restore: { events.append("restore:\($0)") }),
      .consumed(91))
    XCTAssertEqual(events, ["mask", "restore:76"])
  }

  /// Selective interrupt wake keeps nonmatching waiters queued while masking
  /// the bounded scan and publication sequence.
  func testInterruptMatchingWakeLeavesOtherWaitersQueued() throws {
    let rig = EdgeQueueRig(capacity: 2)
    let first = try XCTUnwrap(ticket(rig.queue.pointee.prepare(thread: 1, context: 1, selector: 1) { nil }))
    let second = try XCTUnwrap(ticket(rig.queue.pointee.prepare(thread: 2, context: 2, selector: 2) { nil }))
    var events: [String] = []
    XCTAssertEqual(
      rig.queue.pointee.wakeMatchingInterrupts(
        count: .max, bits: 1, snapshot: 44,
        mask: {
          events.append("mask")
          return 78
        },
        restore: { events.append("restore:\($0)") }
      ) { events.append("ready:\($0.thread)") },
      1)
    XCTAssertEqual(events, ["mask", "ready:1", "restore:78"])
    XCTAssertEqual(rig.queue.pointee.queuedCount(), 1)
    XCTAssertEqual(rig.queue.pointee.finish(first, as: .cancelled), .alreadyWoken(44))
    XCTAssertEqual(rig.queue.pointee.finish(second, as: .cancelled), .ended)
  }

  /// The caller-shaped pause belongs to the short queue gate, not to waiting
  /// for the edge condition. Wake publication runs inside that gate, so
  /// contenders started there can enter only through the shaped spinlock
  /// retry. The same exact edge covers admission and timeout resolution
  /// without making condition waiting itself a spin.
  func testQueueGatePauseShapesAdmissionAndFinishContentionOnly() throws {
    let rig = EdgeQueueRig(capacity: 2)
    var fastPauses = 0
    let first = try XCTUnwrap(ticket(rig.queue.pointee.prepare(
      pause: { fastPauses += 1 },
      thread: 1, context: 2,
      sample: { nil })))
    XCTAssertEqual(fastPauses, 0)

    let admissionPauses = Atomic<Int>(0)
    let finishPauses = Atomic<Int>(0)
    let admissionResult = EdgeResultBox<EdgeWaitPrepareResult>()
    let finishResult = EdgeResultBox<EdgeWaitFinishResult>()
    let waiter = Thread {
      admissionResult.store(rig.queue.pointee.prepare(
        pause: { admissionPauses.wrappingAdd(1, ordering: .relaxed) },
        thread: 3, context: 4,
        sample: { nil }))
    }
    let timer = Thread {
      finishResult.store(rig.queue.pointee.finish(
        pause: { finishPauses.wrappingAdd(1, ordering: .relaxed) },
        first, as: .timeout))
    }
    var observedAdmissionPauseInsideGate = false
    var observedFinishPauseInsideGate = false

    XCTAssertEqual(
      rig.queue.pointee.wake(count: 1, snapshot: 91) { wake in
        XCTAssertEqual(wake.ticket, first)
        waiter.start()
        timer.start()
        var spins = 0
        while (admissionPauses.load(ordering: .relaxed) == 0
          || finishPauses.load(ordering: .relaxed) == 0), spins < 200_000_000
        {
          spins += 1
        }
        observedAdmissionPauseInsideGate = admissionPauses.load(ordering: .relaxed) != 0
        observedFinishPauseInsideGate = finishPauses.load(ordering: .relaxed) != 0
      },
      1)
    while !waiter.isFinished || !timer.isFinished {
      Thread.sleep(forTimeInterval: 0.001)
    }

    XCTAssertTrue(observedAdmissionPauseInsideGate)
    XCTAssertTrue(observedFinishPauseInsideGate)
    let admitted = try XCTUnwrap(ticket(try XCTUnwrap(admissionResult.load())))
    XCTAssertEqual(try XCTUnwrap(finishResult.load()), .alreadyWoken(91))
    XCTAssertEqual(rig.queue.pointee.queuedCount(), 1)
    XCTAssertEqual(rig.queue.pointee.consumeWake(first), .consumed(91))
    XCTAssertEqual(rig.queue.pointee.finish(admitted, as: .cancelled), .ended)
  }

  /// Prepare/wake turnover is a bounded linked-list operation at every
  /// capacity, not a scan of free or completed slots.
  func testPrepareWakeTurnoverBenchmark() {
    let rig = EdgeQueueRig(capacity: 256)
    measure {
      for round in 0..<64 {
        var last: EdgeWaitTicket?
        for i in 0..<256 {
          if case .queued(let ticket) = rig.queue.pointee.prepare(
            thread: UInt64(i + 1), context: UInt64(round + 1), sample: { nil })
          { last = ticket }
        }
        XCTAssertNotNil(last)
        var woken: [EdgeWake] = []
        XCTAssertEqual(rig.queue.pointee.wake(count: .max) { woken.append($0) }, 256)
        for wake in woken {
          guard case .consumed = rig.queue.pointee.consumeWake(wake.ticket) else {
            XCTFail("wake completion was not consumable")
            break
          }
        }
      }
    }
  }

  /// Timed admission adds only the two bounded clock samples to the same
  /// constant-time queue insertion path.
  func testTimedPrepareWakeTurnoverBenchmark() {
    let rig = EdgeQueueRig(capacity: 256)
    measure {
      for round in 0..<64 {
        var queued = 0
        for i in 0..<256 {
          if case .queued = rig.queue.pointee.prepareTimed(
            thread: UInt64(i + 1), context: UInt64(round + 1), deadline: .max,
            now: { 0 }, sample: { nil })
          { queued += 1 }
        }
        XCTAssertEqual(queued, 256)
        var woken: [EdgeWake] = []
        XCTAssertEqual(rig.queue.pointee.wake(count: .max) { woken.append($0) }, 256)
        for wake in woken {
          guard case .consumed = rig.queue.pointee.consumeWake(wake.ticket) else {
            XCTFail("timed wake completion was not consumable")
            break
          }
        }
      }
    }
  }
}
