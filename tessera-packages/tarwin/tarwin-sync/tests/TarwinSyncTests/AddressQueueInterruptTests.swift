import XCTest

@testable import TarwinSync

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
}
