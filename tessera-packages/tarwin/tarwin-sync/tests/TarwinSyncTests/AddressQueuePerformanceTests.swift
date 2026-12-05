import XCTest

@testable import TarwinSync

final class AddressQueuePerformanceTests: XCTestCase {
  /// Sync.wait and Sync.wake are kernel hot paths. Keep the queue at its
  /// steady-state size while one waiter is woken and rearmed behind the rest;
  /// both operations must stay bucket-indexed list surgery rather than a scan
  /// whose cost depends on the total sleeper count.
  func testWakeAndRearmBenchmarkAtScale() {
    let sleeperCount = 1024
    let buckets = UnsafeMutableBufferPointer<AddressBucket>.allocate(capacity: 64)
    let sleepers = UnsafeMutableBufferPointer<AddressSleeper>.allocate(capacity: sleeperCount)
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
    guard var queue = AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096) else {
      return XCTFail("address queue setup")
    }

    let key = WaitAddress(frame: 7, offset: 0)
    let noChange: (AddressChange) -> Void = { _ in }
    for slot in 0..<sleeperCount {
      guard case .blocked = queue.arm(
        slot: slot, key: key, width: 4, expected: 0, deadline: .max,
        load: { 0 }, now: { 0 }, change: noChange)
      else { return XCTFail("initial waiter \(slot) did not block") }
    }

    var nextSlot = 0
    // `measure` escapes its closure, so capture a copyable pointer to the
    // noncopyable queue rather than the queue itself.
    withUnsafeMutablePointer(to: &queue) { queuePointer in
      measure {
        for _ in 0..<4096 {
          XCTAssertEqual(queuePointer.pointee.wake(key, count: 1, change: noChange), 1)
          guard case .blocked = queuePointer.pointee.arm(
            slot: nextSlot, key: key, width: 4, expected: 0, deadline: .max,
            load: { 0 }, now: { 0 }, change: noChange)
          else {
            XCTFail("woken waiter \(nextSlot) did not rearm")
            return
          }
          nextSlot = (nextSlot + 1) % sleeperCount
        }
      }
    }
  }

  /// Requeue validation and list surgery examine the waiters selected by the
  /// operation, never unrelated queue population. This workload keeps 1,024
  /// sleepers on the source while moving one waiter forward and back; both
  /// directions must remain bucket-indexed constant-time operations.
  func testRequeueSingleWaiterBenchmarkAtScale() {
    let sleeperCount = 1024
    let buckets = UnsafeMutableBufferPointer<AddressBucket>.allocate(capacity: 64)
    let sleepers = UnsafeMutableBufferPointer<AddressSleeper>.allocate(capacity: sleeperCount)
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
    guard var queue = AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096) else {
      return XCTFail("address queue setup")
    }

    let source = WaitAddress(frame: 7, offset: 0)
    let target = WaitAddress(frame: 8, offset: 0)
    let noChange: (AddressChange) -> Void = { _ in }
    for slot in 0..<sleeperCount {
      guard case .blocked = queue.arm(
        slot: slot, key: source, width: 4, expected: 0, deadline: .max,
        load: { 0 }, now: { 0 }, change: noChange)
      else { return XCTFail("initial waiter \(slot) did not block") }
    }

    var forward = true
    withUnsafeMutablePointer(to: &queue) { queuePointer in
      measure {
        for _ in 0..<4096 {
          let result = forward
            ? queuePointer.pointee.requeue(from: source, wake: 0, to: target, move: 1, change: noChange)
            : queuePointer.pointee.requeue(from: target, wake: 0, to: source, move: 1, change: noChange)
          XCTAssertEqual(result?.woken, 0)
          XCTAssertEqual(result?.moved, 1)
          forward.toggle()
        }
      }
    }
  }
  /// Object.wait admission is also a hot scheduler path. With a large live
  /// object-wait population, arming and cancelling one waiter must remain
  /// bucket-indexed slot surgery; the post-insertion publication recheck is
  /// constant-time and must not reintroduce a population scan.
  func testObjectArmAndCancelBenchmarkAtScale() {
    let sleeperCount = 1024
    let buckets = UnsafeMutableBufferPointer<AddressBucket>.allocate(capacity: 64)
    let sleepers = UnsafeMutableBufferPointer<AddressSleeper>.allocate(capacity: sleeperCount)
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
    guard var queue = AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096) else {
      return XCTFail("address queue setup")
    }

    let key = WaitAddress(frame: 19, offset: 0)
    let noChange: (AddressChange) -> Void = { _ in }
    for slot in 0..<(sleeperCount - 1) {
      guard case .blocked = queue.armObject(
        slot: slot, key: key, objectMask: 0x4, deadline: .max,
        load: { 0 }, now: { 0 }, change: noChange)
      else { return XCTFail("initial object waiter \(slot) did not block") }
    }

    let slot = sleeperCount - 1
    withUnsafeMutablePointer(to: &queue) { queuePointer in
      measure {
        for _ in 0..<4096 {
          guard case .blocked(let ticket) = queuePointer.pointee.armObject(
            slot: slot, key: key, objectMask: 0x4, deadline: .max,
            load: { 0 }, now: { 0 }, change: noChange)
          else {
            XCTFail("object waiter did not rearm")
            return
          }
          XCTAssertTrue(queuePointer.pointee.finish(ticket, reason: .cancelled, change: noChange))
        }
      }
    }
  }

}
