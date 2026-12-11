import Synchronization
import XCTest

@testable import TarwinSync

/// Reference-type owner for one noncopyable address queue, so a scripted
/// contending host thread can share the exact fixed storage while the test
/// remains joined inside the queue's lifetime.
private final class AddressQueueRig: @unchecked Sendable {
  let buckets: UnsafeMutableBufferPointer<AddressBucket>
  let sleepers: UnsafeMutableBufferPointer<AddressSleeper>
  let queue: UnsafeMutablePointer<AddressQueue>

  init?() {
    buckets = .allocate(capacity: 16)
    sleepers = .allocate(capacity: 4)
    for index in buckets.indices {
      buckets.baseAddress!.advanced(by: index).initialize(to: AddressBucket())
    }
    for index in sleepers.indices {
      sleepers.baseAddress!.advanced(by: index).initialize(to: AddressSleeper())
    }
    guard let value = AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096) else {
      for index in buckets.indices {
        buckets.baseAddress!.advanced(by: index).deinitialize(count: 1)
      }
      for index in sleepers.indices {
        sleepers.baseAddress!.advanced(by: index).deinitialize(count: 1)
      }
      buckets.deallocate()
      sleepers.deallocate()
      return nil
    }
    queue = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
    queue.initialize(to: value)
  }

  deinit {
    queue.deinitialize(count: 1)
    queue.deallocate()
    for index in buckets.indices {
      buckets.baseAddress!.advanced(by: index).deinitialize(count: 1)
    }
    for index in sleepers.indices {
      sleepers.baseAddress!.advanced(by: index).deinitialize(count: 1)
    }
    buckets.deallocate()
    sleepers.deallocate()
  }
}

/// Sendable host-test storage for handing a started completion thread back
/// after a scripted in-gate scheduler publication starts it.
private final class AddressThreadBox: @unchecked Sendable {
  private let lock = NSLock()
  private var thread: Thread?

  func store(_ value: Thread) {
    lock.lock()
    thread = value
    lock.unlock()
  }

  func load() -> Thread? {
    lock.lock()
    let value = thread
    lock.unlock()
    return value
  }
}

/// Interrupt-safe forms of the §15.2 address queue. The important behavior is
/// the edge ordering: architecture masking surrounds the complete bucket-gate
/// critical section, including the samples and scheduler publications that
/// make each wait edge atomic.
final class AddressQueueInterruptTests: XCTestCase {
  private func withAddressQueue(_ body: (borrowing AddressQueue) throws -> Void) rethrows {
    let buckets = UnsafeMutableBufferPointer<AddressBucket>.allocate(capacity: 16)
    let sleepers = UnsafeMutableBufferPointer<AddressSleeper>.allocate(capacity: 4)
    for i in buckets.indices {
      buckets.baseAddress!.advanced(by: i).initialize(to: AddressBucket())
    }
    for i in sleepers.indices {
      sleepers.baseAddress!.advanced(by: i).initialize(to: AddressSleeper())
    }
    defer {
      for i in buckets.indices {
        buckets.baseAddress!.advanced(by: i).deinitialize(count: 1)
      }
      for i in sleepers.indices {
        sleepers.baseAddress!.advanced(by: i).deinitialize(count: 1)
      }
      buckets.deallocate()
      sleepers.deallocate()
    }
    guard let queue = AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096) else {
      return XCTFail("address queue setup")
    }
    try body(queue)
  }

  private func blocked(_ result: ArmResult) -> SleepTicket? {
    if case .blocked(let ticket) = result { return ticket }
    return nil
  }

  func testInterruptSleepAdmissionAndTimeoutKeepTheirEdgesMasked() throws {
    try withAddressQueue { queue in
      var events: [String] = []
      let result = queue.armSleepInterrupts(
        slot: 1, deadline: 500,
        mask: {
          events.append("mask")
          return 51
        },
        restore: { token in events.append("restore:\(token)") },
        now: {
          events.append("now")
          return 0
        },
        change: { event in
          if case .block = event { events.append("block") }
        })
      let ticket = try XCTUnwrap(blocked(result))
      XCTAssertEqual(events, ["mask", "now", "block", "restore:51"])

      events.removeAll()
      let finished = queue.finishInterrupts(
        ticket, reason: .timeout,
        mask: {
          events.append("mask")
          return 52
        },
        restore: { token in events.append("restore:\(token)") },
        change: { event in
          if case .ready(_, _, _, let reason) = event { events.append("ready:\(reason)") }
        })
      XCTAssertTrue(finished)
      XCTAssertEqual(events, ["mask", "ready:timeout", "restore:52"])
    }
  }

  func testInterruptObjectAdmissionAndPublicationKeepBothEdgesMasked() throws {
    let key = WaitAddress(frame: 9, offset: 0)
    withAddressQueue { queue in
      var events: [String] = []
      let result = queue.armObjectInterrupts(
        slot: 0, key: key, objectMask: 0x4, deadline: .max,
        mask: {
          events.append("mask")
          return 61
        },
        restore: { token in events.append("restore:\(token)") },
        load: {
          events.append("load")
          return 0
        },
        now: { 0 },
        change: { event in
          if case .block = event { events.append("block") }
        })
      guard case .blocked(let ticket) = result else {
        return XCTFail("unmatched object level did not queue")
      }
      XCTAssertEqual(events, ["mask", "load", "load", "block", "restore:61"])

      events.removeAll()
      let woken = queue.wakeObjectInterrupts(
        key, signals: 0x4,
        mask: {
          events.append("mask")
          return 62
        },
        restore: { token in events.append("restore:\(token)") },
        change: { event in
          if case .ready = event { events.append("ready") }
        })
      XCTAssertEqual(woken, 1)
      XCTAssertEqual(events, ["mask", "ready", "restore:62"])
      XCTAssertEqual(queue.objectWakeSnapshot(ticket), 0x4)
    }
  }

  func testInterruptRequeueAndWakeKeepMovePublicationInsideOneMask() throws {
    let source = WaitAddress(frame: 12, offset: 0)
    let target = WaitAddress(frame: 13, offset: 0)
    try withAddressQueue { queue in
      var events: [String] = []
      let arm = queue.armInterrupts(
        slot: 2, key: source, width: 4, expected: 5, deadline: 500,
        mask: {
          events.append("mask")
          return 71
        },
        restore: { token in events.append("restore:\(token)") },
        load: {
          events.append("load")
          return 5
        },
        now: {
          events.append("now")
          return 0
        },
        change: { event in
          if case .block = event { events.append("block") }
        })
      _ = try XCTUnwrap(blocked(arm))
      XCTAssertEqual(events, ["mask", "load", "now", "block", "restore:71"])

      events.removeAll()
      let moved = queue.requeueInterrupts(
        from: source, wake: 0, to: target, move: 1,
        mask: {
          events.append("mask")
          return 72
        },
        restore: { token in events.append("restore:\(token)") },
        newOwner: { 23 },
        change: { event in
          if case .move(_, _, _, _, let owner) = event { events.append("move:\(owner)") }
        })
      XCTAssertEqual(moved?.woken, 0)
      XCTAssertEqual(moved?.moved, 1)
      XCTAssertEqual(events, ["mask", "move:23", "restore:72"])

      events.removeAll()
      let woken = queue.wakeInterrupts(
        target, count: 1,
        mask: {
          events.append("mask")
          return 73
        },
        restore: { token in events.append("restore:\(token)") },
        change: { event in
          if case .ready = event { events.append("ready") }
        })
      XCTAssertEqual(woken, 1)
      XCTAssertEqual(events, ["mask", "ready", "restore:73"])
    }
  }

  /// Relaxation hints shape only bucket-gate contention retries. Uncontended
  /// admission and completion are silent; a completion started while its
  /// bucket gate is held by the final insertion publication invokes its exact
  /// hint before winning the same FIFO gate after publication.
  func testBucketGatePauseShapesContentionOnly() throws {
    guard let rig = AddressQueueRig() else { return XCTFail("address queue setup") }
    var fastPauses = 0
    let fastPause = { fastPauses += 1 }
    var fastEvents = 0
    let fastArm = rig.queue.pointee.armSleep(
      pause: fastPause,
      slot: 0, deadline: .max, now: { 0 },
      change: { _ in fastEvents += 1 })
    guard case .blocked(let fastTicket) = fastArm else {
      return XCTFail("uncontended sleep did not block")
    }
    XCTAssertTrue(
      rig.queue.pointee.finish(
        pause: fastPause,
        fastTicket, reason: .timeout,
        change: { _ in fastEvents += 1 }))
    XCTAssertEqual(fastEvents, 2)
    XCTAssertEqual(fastPauses, 0)

    let pauses = Atomic<Int>(0)
    let finishResult = Atomic<Int>(0)
    let threadBox = AddressThreadBox()
    var observedPauseInsideGate = false
    let contendedArm = rig.queue.pointee.armSleep(
      slot: 1, deadline: .max, now: { 0 },
      change: { event in
        guard case .block(let ticket, _, _) = event else { return }
        let contender = Thread {
          let completed = rig.queue.pointee.finish(
            pause: { pauses.wrappingAdd(1, ordering: .relaxed) },
            ticket, reason: .cancelled,
            change: { _ in })
          finishResult.store(completed ? 1 : 2, ordering: .releasing)
        }
        threadBox.store(contender)
        contender.start()
        var spins = 0
        while pauses.load(ordering: .acquiring) == 0, spins < 200_000_000 {
          spins += 1
        }
        observedPauseInsideGate = pauses.load(ordering: .acquiring) != 0
      })
    guard case .blocked = contendedArm else {
      return XCTFail("contended sleep did not block")
    }
    XCTAssertTrue(observedPauseInsideGate)
    XCTAssertGreaterThan(pauses.load(ordering: .acquiring), 0)
    let thread = try XCTUnwrap(threadBox.load())
    while !thread.isFinished { Thread.sleep(forTimeInterval: 0.001) }
    XCTAssertEqual(finishResult.load(ordering: .acquiring), 1)
  }
}
