import XCTest

@testable import TarwinSync

/// `AddressQueue.armSleep` and the table a ticket belongs to (Tarwin §15.2,
/// the queue under `Thread.sleep`).
final class SleepTests: XCTestCase {
  private final class Table {
    let buckets: UnsafeMutableBufferPointer<AddressBucket>
    let sleepers: UnsafeMutableBufferPointer<AddressSleeper>
    let queue: UnsafeMutablePointer<AddressQueue>
    init(buckets count: Int, sleepers slots: Int) {
      buckets = .allocate(capacity: count)
      sleepers = .allocate(capacity: slots)
      for i in buckets.indices { (buckets.baseAddress! + i).initialize(to: AddressBucket()) }
      for i in sleepers.indices { (sleepers.baseAddress! + i).initialize(to: AddressSleeper()) }
      queue = .allocate(capacity: 1)
      queue.initialize(to: AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)!)
    }
    deinit {
      queue.deinitialize(count: 1)
      queue.deallocate()
      buckets.deallocate()
      sleepers.deallocate()
    }
  }

  private func blocked(_ result: ArmResult) -> SleepTicket? {
    if case .blocked(let ticket) = result { return ticket }
    return nil
  }

  func testASleeperEndsOnlyThroughItsTicket() throws {
    let table = Table(buckets: 16, sleepers: 4)
    var events: [AddressChange] = []
    let ticket = try XCTUnwrap(
      blocked(table.queue.pointee.armSleep(slot: 1, deadline: 500, now: { 100 }) { events.append($0) }))
    guard case .block(let announced, let key, let owner)? = events.first else {
      return XCTFail("no block event")
    }
    XCTAssertEqual(announced, ticket)
    XCTAssertEqual(owner, 0)
    // No wake by address reaches it: its own key is refused as no word's,
    // and no word of any page shares it.
    XCTAssertNil(table.queue.pointee.wake(key, count: .max) { events.append($0) })
    XCTAssertNil(
      table.queue.pointee.requeue(
        from: key, wake: 1, to: WaitAddress(frame: 1, offset: 0), move: 1) { events.append($0) })
    for frame in UInt64(0)..<64 {
      for offset in stride(from: UInt32(0), to: 4096, by: 4) {
        XCTAssertEqual(
          table.queue.pointee.wake(WaitAddress(frame: frame, offset: offset), count: .max) { _ in }, 0)
      }
    }
    // Nor does a wait armed on the sleeper's key share its chain: it is refused.
    guard
      case .invalidArgument = table.queue.pointee.arm(
        slot: 2, key: key, width: 4, expected: 0, deadline: .max, load: { 0 }, now: { 0 },
        change: { events.append($0) })
    else { return XCTFail("armed a wait on a sleeper's key") }
    XCTAssertEqual(events.count, 1)
    XCTAssertTrue(table.queue.pointee.finish(ticket, reason: .timeout) { events.append($0) })
    guard case .ready(let ended, _, _, let reason)? = events.last else {
      return XCTFail("no ready event")
    }
    XCTAssertEqual(ended, ticket)
    XCTAssertEqual(reason, .timeout)
    // Completed once.
    XCTAssertFalse(table.queue.pointee.finish(ticket, reason: .cancelled) { _ in })
  }

  func testADeadlineAlreadyPassedDoesNotSleep() {
    let table = Table(buckets: 16, sleepers: 4)
    var changes = 0
    guard case .timeout = table.queue.pointee.armSleep(slot: 0, deadline: 100, now: { 100 }, change: { _ in changes += 1 })
    else { return XCTFail("slept past its deadline") }
    XCTAssertEqual(changes, 0)
    // The slot is free for the next wait.
    XCTAssertNotNil(blocked(table.queue.pointee.armSleep(slot: 0, deadline: .max, now: { 0 }) { _ in }))
  }

  func testASlotSleepsOnceAtATime() throws {
    let table = Table(buckets: 16, sleepers: 4)
    let first = try XCTUnwrap(
      blocked(table.queue.pointee.armSleep(slot: 2, deadline: .max, now: { 0 }) { _ in }))
    guard case .badState = table.queue.pointee.armSleep(slot: 2, deadline: .max, now: { 0 }, change: { _ in })
    else { return XCTFail("armed twice") }
    guard case .invalidArgument = table.queue.pointee.armSleep(slot: 4, deadline: .max, now: { 0 }, change: { _ in })
    else { return XCTFail("armed a slot the table does not have") }
    XCTAssertTrue(table.queue.pointee.finish(first, reason: .cancelled) { _ in })
    // The earlier sleep's ticket does not end the next sleep of the slot.
    let second = try XCTUnwrap(
      blocked(table.queue.pointee.armSleep(slot: 2, deadline: .max, now: { 0 }) { _ in }))
    XCTAssertNotEqual(first, second)
    XCTAssertFalse(table.queue.pointee.finish(first, reason: .timeout) { _ in })
    XCTAssertTrue(table.queue.pointee.finish(second, reason: .timeout) { _ in })
  }

  /// Two tables number their sleeps independently, so the same slot's nth
  /// sleep in each would otherwise look alike: a late timer of one table
  /// must not end a sleep in the other.
  func testATicketCompletesNothingInAnotherTable() throws {
    let one = Table(buckets: 16, sleepers: 4)
    let other = Table(buckets: 16, sleepers: 4)
    let ticket = try XCTUnwrap(
      blocked(one.queue.pointee.armSleep(slot: 3, deadline: .max, now: { 0 }) { _ in }))
    let twin = try XCTUnwrap(
      blocked(
        other.queue.pointee.arm(
          slot: 3, key: WaitAddress(frame: 9, offset: 8), width: 4, expected: 0, deadline: .max,
          load: { 0 }, now: { 0 }, change: { _ in })))
    XCTAssertNotEqual(ticket, twin)
    XCTAssertTrue(one.queue.pointee.issued(ticket))
    XCTAssertFalse(other.queue.pointee.issued(ticket))
    XCTAssertFalse(other.queue.pointee.finish(ticket, reason: .timeout) { _ in })
    XCTAssertFalse(one.queue.pointee.finish(twin, reason: .timeout) { _ in })
    XCTAssertNil(other.queue.pointee.objectWakeSnapshot(ticket))
    // Both are still asleep, each ended by its own table.
    XCTAssertTrue(other.queue.pointee.finish(twin, reason: .woken) { _ in })
    XCTAssertTrue(one.queue.pointee.finish(ticket, reason: .cancelled) { _ in })
  }

  /// Going to sleep and being timed out costs the same beside a thousand
  /// other sleepers as beside a quarter of a million: each sleeper is found
  /// by its slot and unlinked from its chain, and no chain is walked.
  func testSleepAndExpiryBenchmarkAtScale() throws {
    func cpu() -> UInt64 {
      var ts = timespec()
      clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
      return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
    }
    var costs: [Double] = []
    for others in [1_000, 250_000] {
      let table = Table(buckets: 1 << 10, sleepers: others + 1)
      for slot in 1...others {
        XCTAssertNotNil(
          blocked(table.queue.pointee.armSleep(slot: slot, deadline: .max, now: { 0 }) { _ in }))
      }
      let rounds = 200_000
      var best = UInt64.max
      for _ in 0..<5 {
        let start = cpu()
        for _ in 0..<rounds {
          guard
            case .blocked(let ticket) = table.queue.pointee.armSleep(
              slot: 0, deadline: .max, now: { 0 }, change: { _ in })
          else { return XCTFail("did not sleep") }
          guard table.queue.pointee.finish(ticket, reason: .timeout, change: { _ in }) else {
            return XCTFail("did not expire")
          }
        }
        best = min(best, cpu() - start)
      }
      costs.append(Double(best) / Double(rounds))
      print("SleepTests.sleepAndExpire beside \(others) sleepers: \(costs.last!) ns per sleep")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }
/// `validWakeKey` is exactly the question the wake publication edge asks:
  /// alignment and in-page fit at the fixed 32-bit wake width, nothing else.
  func testValidWakeKeyMatchesWakePublicationRefusal() {
    let table = Table(buckets: 16, sleepers: 4)
    // Naturally aligned in-page keys are valid, including the last word.
    XCTAssertTrue(table.queue.pointee.validWakeKey(WaitAddress(frame: 1, offset: 0)))
    XCTAssertTrue(table.queue.pointee.validWakeKey(WaitAddress(frame: 1, offset: 4092)))
    // Misaligned, unaligned-width and out-of-page keys are refused exactly as
    // the wake edge refuses them.
    for bad in [UInt32(1), 2, 3, 4093, 4096] {
      let key = WaitAddress(frame: 1, offset: bad)
      XCTAssertFalse(table.queue.pointee.validWakeKey(key))
      XCTAssertNil(table.queue.pointee.wake(key, count: 1) { _ in })
      XCTAssertNil(table.queue.pointee.wakeObject(key, signals: 1) { _ in })
    }
    // A valid key publishes, finding no waiters.
    XCTAssertEqual(
      table.queue.pointee.wake(WaitAddress(frame: 1, offset: 4092), count: 1) { _ in }, 0)
    XCTAssertEqual(
      table.queue.pointee.wakeObject(WaitAddress(frame: 1, offset: 4092), signals: 1) { _ in }, 0)
  }
}

