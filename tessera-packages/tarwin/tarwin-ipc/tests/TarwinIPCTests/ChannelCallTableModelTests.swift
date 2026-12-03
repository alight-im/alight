import TarwinIPC
import XCTest

/// Tarwin §16.5: a pending call ends exactly once, by its reply, its
/// deadline, a cancellation or the peer's close, and whatever arrives for it
/// afterwards finds nothing. Random histories are run against a dictionary
/// that states that rule directly.
final class ChannelCallTableModelTests: XCTestCase {
  private struct Live {
    let deadline: UInt64
    let key: UInt64
    let reservation: ChannelCallReservation
    let operation: PortOperation
  }

  private struct Generator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9e37_79b9_7f4a_7c15
      var x = state
      x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
      x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
      return x ^ (x >> 31)
    }
    mutating func below(_ bound: UInt64) -> UInt64 { next() % bound }
  }

  private func check(
    _ pending: PendingChannelCall, is transaction: UInt64, _ live: Live,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(pending.transaction, transaction, file: file, line: line)
    XCTAssertEqual(pending.deadline, live.deadline, file: file, line: line)
    XCTAssertEqual(pending.key, live.key, file: file, line: line)
    XCTAssertEqual(pending.operation, live.operation, file: file, line: line)
    XCTAssertEqual(pending.response.bytesAddress, transaction << 8, file: file, line: line)
  }

  func testRandomHistoriesEndEveryCallExactlyOnce() {
    for seed in 1...6 as ClosedRange<UInt64> {
      let capacity = 2 + Int(seed)
      let steps = 2_500
      // Completion reservations are never finished here, so the port holds
      // one for every call the history opens.
      let harness = ChannelCallHarness(capacity: capacity, portCapacity: steps + 1)
      var random = Generator(state: seed &* 0x1234_5678_9abc_def1)
      var live: [UInt64: Live] = [:]
      var ended: [Live] = []
      var now: UInt64 = 1

      for step in 0..<steps {
        switch random.below(10) {
        case 0, 1, 2, 3:
          let transaction = random.below(UInt64(capacity) * 2 + 2)
          let deadline: UInt64 =
            random.below(3) == 0 ? .max : now &+ random.below(12) &- 2
          let key = 1 + random.below(4)
          let acceptable =
            transaction != 0 && live.count < capacity && live[transaction] == nil
            && (deadline == .max || now < deadline)
          switch harness.begin(transaction, deadline: deadline, key: key, now: now) {
          case .reserved(let reservation):
            XCTAssertTrue(acceptable, "seed \(seed) step \(step): began an unacceptable call")
            if random.below(5) == 0 {
              XCTAssertTrue(harness.table.abandon(reservation))
              XCTAssertFalse(harness.table.abandon(reservation))
              XCTAssertFalse(harness.table.wouldMatchResponse(transaction: transaction))
            } else {
              guard let operation = harness.activate(reservation) else {
                return XCTFail("seed \(seed) step \(step): activation failed")
              }
              XCTAssertFalse(harness.table.activate(reservation, operation: operation))
              XCTAssertFalse(harness.table.abandon(reservation))
              live[transaction] = Live(
                deadline: deadline, key: key, reservation: reservation, operation: operation)
            }
          case .invalidTransaction:
            XCTAssertEqual(transaction, 0)
          case .duplicate:
            XCTAssertNotNil(live[transaction])
          case .noSpace:
            XCTAssertEqual(live.count, capacity)
          case .expired:
            XCTAssertTrue(deadline != .max && now >= deadline)
          case .invalidProcess:
            XCTFail("seed \(seed) step \(step): the process was valid")
          }
        case 4, 5:
          let transaction = random.below(UInt64(capacity) * 2 + 2)
          XCTAssertEqual(
            harness.table.wouldMatchResponse(transaction: transaction), live[transaction] != nil)
          switch harness.table.matchResponse(transaction: transaction, now: now) {
          case .none:
            XCTAssertNil(live[transaction], "seed \(seed) step \(step): a live call had no match")
          case .matched(let pending):
            guard let call = live.removeValue(forKey: transaction) else {
              return XCTFail("seed \(seed) step \(step): matched a call that was not pending")
            }
            XCTAssertTrue(call.deadline == .max || now < call.deadline)
            check(pending, is: transaction, call)
            ended.append(call)
          case .expired(let pending):
            guard let call = live.removeValue(forKey: transaction) else {
              return XCTFail("seed \(seed) step \(step): expired a call that was not pending")
            }
            XCTAssertTrue(call.deadline != .max && now >= call.deadline)
            check(pending, is: transaction, call)
            ended.append(call)
          }
        case 6:
          // Sorted, so a seed replays the same history in every process.
          guard let transaction = live.keys.sorted().randomElement(using: &random),
            let call = live[transaction]
          else { continue }
          guard let pending = harness.table.cancelOperation(call.operation) else {
            return XCTFail("seed \(seed) step \(step): a live call could not be cancelled")
          }
          check(pending, is: transaction, call)
          live[transaction] = nil
          ended.append(call)
        case 7:
          var due = Set(
            live.filter { $0.value.deadline != .max && now >= $0.value.deadline }.keys)
          while let pending = harness.table.takeExpired(now: now) {
            guard due.remove(pending.transaction) != nil,
              let call = live.removeValue(forKey: pending.transaction)
            else { return XCTFail("seed \(seed) step \(step): expired a call that was not due") }
            check(pending, is: pending.transaction, call)
            ended.append(call)
          }
          XCTAssertTrue(due.isEmpty, "seed \(seed) step \(step): due calls were left pending")
        case 8:
          guard random.below(8) == 0 else {
            now &+= random.below(6)
            continue
          }
          while let pending = harness.table.takePeerClosed() {
            guard let call = live.removeValue(forKey: pending.transaction) else {
              return XCTFail("seed \(seed) step \(step): closed a call that was not pending")
            }
            check(pending, is: pending.transaction, call)
            ended.append(call)
          }
          XCTAssertTrue(live.isEmpty, "seed \(seed) step \(step): a close left calls pending")
        default:
          // Whatever is left of a call that has ended reaches nothing, even
          // when its slot now holds another call.
          guard let old = ended.randomElement(using: &random) else { continue }
          XCTAssertNil(harness.table.cancelOperation(old.operation))
          XCTAssertFalse(harness.table.abandon(old.reservation))
          XCTAssertFalse(harness.table.activate(old.reservation, operation: old.operation))
        }

        XCTAssertEqual(harness.table.count, live.count, "seed \(seed) step \(step)")
        XCTAssertEqual(
          harness.table.nextDeadline, live.values.map(\.deadline).filter { $0 != .max }.min(),
          "seed \(seed) step \(step)")
        if ended.count > 64 { ended.removeFirst(32) }
      }
    }
  }
}
