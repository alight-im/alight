import TarwinSched
import TarwinSync
import TarwinWaitDonation
import XCTest

/// Tarwin §15.2 with §12.2 rule 3: a thread that waits on a 32-bit word
/// lends its class to the owner the word names, for as long as it waits.
final class WaitDonationTests: XCTestCase {
  func testAWaiterRaisesTheOwnerUntilItIsWoken() {
    let rig = Rig(threads: 8)
    let cpu = OneCPU()
    cpu.add(1, SchedClass.background)
    cpu.add(2, SchedClass.normal)
    cpu.add(3, SchedClass.interactive)
    XCTAssertEqual(cpu.running, 3)

    // The interactive thread blocks on a word the background thread owns.
    rig.wait(3, slot: 3, on: Rig.word(7), owner: 1, cpu)
    cpu.block(3)
    XCTAssertEqual(cpu.running, 1, "the owner runs ahead of the default thread")

    XCTAssertEqual(rig.wake(Rig.word(7), 1, by: 1, cpu), 1)
    cpu.wake(3)
    cpu.block(3)
    XCTAssertEqual(cpu.running, 2, "the owner is in its own class again")
  }

  func testATimeoutOrACancellationEndsTheLoan() {
    for reason in [WaitEnd.timeout, .cancelled] {
      let rig = Rig(threads: 8)
      let cpu = OneCPU()
      cpu.add(1, SchedClass.background)
      cpu.add(2, SchedClass.normal)
      cpu.add(3, SchedClass.interactive, runnable: false)
      let ticket = rig.wait(3, slot: 3, on: Rig.word(7), owner: 1, cpu)!
      XCTAssertEqual(cpu.running, 1)
      XCTAssertTrue(
        rig.queue.finish(ticket, reason: reason) {
          rig.donation.apply($0, thread: 2, scheduler: cpu)
        })
      XCTAssertEqual(cpu.running, 2)
    }
  }

  func testTheHighestWaiterDecidesAndTheRestStillCountWhenItLeaves() {
    let rig = Rig(threads: 8)
    let cpu = OneCPU()
    cpu.add(1, SchedClass.background, runnable: false)
    cpu.add(2, SchedClass.utility, runnable: false)
    cpu.add(3, SchedClass.interactive, runnable: false)
    rig.wait(2, slot: 2, on: Rig.word(7), owner: 1, cpu)
    XCTAssertEqual(cpu.lent[1], SchedClass.utility)
    let high = rig.wait(3, slot: 3, on: Rig.word(7), owner: 1, cpu)!
    XCTAssertEqual(cpu.lent[1], SchedClass.interactive)
    XCTAssertTrue(
      rig.queue.finish(high, reason: .timeout) { rig.donation.apply($0, thread: 1, scheduler: cpu) })
    XCTAssertEqual(cpu.lent[1], SchedClass.utility)
    XCTAssertEqual(rig.wake(Rig.word(7), .max, by: 1, cpu), 1)
    XCTAssertNil(cpu.lent[1])
  }

  func testALowerWaiterLendsNothing() {
    let rig = Rig(threads: 8)
    let cpu = OneCPU()
    cpu.add(1, SchedClass.initiated, runnable: false)
    cpu.add(2, SchedClass.utility, runnable: false)
    rig.wait(2, slot: 2, on: Rig.word(7), owner: 1, cpu)
    XCTAssertNil(cpu.lent[1])
  }

  /// §15.2: a moved waiter stops donating to the owner of the word it left
  /// and donates to the owner the target word names.
  func testARequeuedWaiterLendsToTheTargetsOwner() {
    let rig = Rig(threads: 8)
    let cpu = OneCPU()
    cpu.add(1, SchedClass.background, runnable: false)
    cpu.add(4, SchedClass.background, runnable: false)
    cpu.add(2, SchedClass.normal)
    cpu.add(3, SchedClass.interactive, runnable: false)
    cpu.wake(1)
    cpu.wake(4)
    rig.wait(3, slot: 3, on: Rig.word(7), owner: 1, cpu)
    XCTAssertEqual(cpu.running, 1)

    let moved = rig.queue.requeue(
      from: Rig.word(7), wake: 0, to: Rig.word(9), move: 1, newOwner: { 4 },
      change: { rig.donation.apply($0, thread: 2, scheduler: cpu) })
    XCTAssertEqual(moved?.moved, 1)
    XCTAssertNil(cpu.lent[1])
    XCTAssertEqual(cpu.lent[4], SchedClass.interactive)
    XCTAssertEqual(cpu.running, 4)

    XCTAssertEqual(rig.wake(Rig.word(9), 1, by: 4, cpu), 1)
    XCTAssertEqual(cpu.running, 2)
  }

  func testAWaiterMovedFromAnUnownedWordBeginsToLend() {
    let rig = Rig(threads: 8)
    let cpu = OneCPU()
    cpu.add(4, SchedClass.background, runnable: false)
    cpu.add(3, SchedClass.interactive, runnable: false)
    rig.wait(3, slot: 3, on: Rig.word(7), owner: 0, cpu)
    XCTAssertEqual(cpu.lendCalls, 0)
    _ = rig.queue.requeue(
      from: Rig.word(7), wake: 0, to: Rig.word(9), move: 1, newOwner: { 4 },
      change: { rig.donation.apply($0, thread: 4, scheduler: cpu) })
    XCTAssertEqual(cpu.lent[4], SchedClass.interactive)
  }

  /// §12.2 rule 3 "through any chain": the kinds of wait share one graph.
  func testALoanCrossesAChainOfDifferentWaits() {
    let rig = Rig(threads: 8)
    let cpu = OneCPU()
    cpu.add(1, SchedClass.utility, runnable: false)
    cpu.add(5, SchedClass.background)
    cpu.add(2, SchedClass.normal)
    cpu.add(3, SchedClass.interactive, runnable: false)
    // Thread 1 sleeps on a kernel mutex thread 5 holds.
    XCTAssertTrue(rig.donation.begin(.mutex, waiter: 1, owner: 5, scheduler: cpu))
    XCTAssertEqual(cpu.running, 2, "a utility waiter does not pass the default thread")
    rig.wait(3, slot: 3, on: Rig.word(7), owner: 1, cpu)
    XCTAssertEqual(cpu.lent[1], SchedClass.interactive)
    XCTAssertEqual(cpu.running, 5, "the mutex holder runs for the interactive waiter")

    XCTAssertEqual(rig.wake(Rig.word(7), 1, by: 1, cpu), 1)
    XCTAssertEqual(cpu.lent[5], SchedClass.utility)
    XCTAssertEqual(cpu.running, 2)
    XCTAssertTrue(rig.donation.end(.mutex, waiter: 1, owner: 5, scheduler: cpu))
    XCTAssertNil(cpu.lent[5])
    XCTAssertFalse(rig.donation.end(.mutex, waiter: 1, owner: 5, scheduler: cpu))
  }

  func testAReclassifiedWaiterLendsItsNewClass() {
    let rig = Rig(threads: 8)
    let cpu = OneCPU()
    cpu.add(1, SchedClass.background)
    cpu.add(2, SchedClass.normal)
    cpu.add(3, SchedClass.utility, runnable: false)
    rig.wait(3, slot: 3, on: Rig.word(7), owner: 1, cpu)
    XCTAssertEqual(cpu.running, 2)

    cpu.classes[3] = SchedClass.interactive
    XCTAssertTrue(cpu.heart.reclassify(3, qos: SchedClass.interactive, now: 0))
    rig.donation.classChanged(of: 3, scheduler: cpu)
    XCTAssertEqual(cpu.running, 1)

    // The owner's own class rises above its waiter's: nothing is lent.
    cpu.classes[3] = SchedClass.utility
    XCTAssertTrue(cpu.heart.reclassify(3, qos: SchedClass.utility, now: 0))
    rig.donation.classChanged(of: 3, scheduler: cpu)
    XCTAssertEqual(cpu.lent[1], SchedClass.utility)
    cpu.classes[1] = SchedClass.initiated
    XCTAssertTrue(cpu.heart.reclassify(1, qos: SchedClass.initiated, now: 0))
    rig.donation.classChanged(of: 1, scheduler: cpu)
    XCTAssertNil(cpu.lent[1])
  }

  func testAnOwnerThatIsGoneIsLentNothingAndBreaksNoChain() {
    let rig = Rig(threads: 8)
    let cpu = OneCPU()
    cpu.add(5, SchedClass.background, runnable: false)
    cpu.add(1, SchedClass.utility, runnable: false)
    cpu.add(3, SchedClass.interactive, runnable: false)
    cpu.add(6, SchedClass.initiated, runnable: false)
    // No live thread 9: the wait sleeps, nothing is lent.
    rig.wait(6, slot: 6, on: Rig.word(11), owner: 9, cpu)
    XCTAssertEqual(cpu.lendCalls, 0)
    XCTAssertEqual(rig.wake(Rig.word(11), 1, by: 5, cpu), 1)

    // 3 waits on 1, 1 on 5; then 1 exits while the waits stand.
    XCTAssertTrue(rig.donation.begin(.mutex, waiter: 1, owner: 5, scheduler: cpu))
    rig.wait(3, slot: 3, on: Rig.word(7), owner: 1, cpu)
    XCTAssertEqual(cpu.lent[5], SchedClass.interactive)
    cpu.exit(1)
    rig.donation.classChanged(of: 1, scheduler: cpu)
    XCTAssertEqual(
      cpu.lent[5], SchedClass.interactive, "the loan of 3 still crosses the thread that is gone")
    XCTAssertEqual(rig.wake(Rig.word(7), 1, by: 5, cpu), 1)
    XCTAssertNil(cpu.lent[5], "a thread that is gone lends nothing of its own")
    XCTAssertTrue(rig.donation.end(.mutex, waiter: 1, owner: 5, scheduler: cpu))
    XCTAssertNil(cpu.lent[5])
  }

  /// A deadline waiter cannot lend its reservation; its owner runs in the
  /// highest class a wait gives, and a deadline owner is lent nothing.
  func testADeadlineWaiterLendsTheInteractiveClass() {
    let rig = Rig(threads: 8)
    let ledger = Ledger(threads: 8, qos: SchedClass.background)
    ledger.classes[3] = SchedClass.deadline
    rig.wait(3, slot: 3, on: Rig.word(7), owner: 1, ledger)
    XCTAssertEqual(ledger.lent[1], SchedClass.interactive)
    ledger.classes[2] = SchedClass.deadline
    ledger.classes[4] = SchedClass.interactive
    rig.wait(4, slot: 4, on: Rig.word(9), owner: 2, ledger)
    XCTAssertEqual(ledger.lent[2], 0)
  }

  func testWaitsWithoutAnOwnerNeverReachTheScheduler() {
    let rig = Rig(threads: 8)
    let cpu = OneCPU()
    cpu.add(3, SchedClass.interactive, runnable: false)
    let change: (AddressChange) -> Void = { rig.donation.apply($0, thread: 3, scheduler: cpu) }
    // A 64-bit word.
    guard
      case .blocked = rig.queue.arm(
        slot: 3, key: Rig.word(7), width: 8, expected: 1, deadline: .max, load: { 1 },
        now: { 0 }, change: change)
    else { return XCTFail() }
    XCTAssertEqual(rig.wake(Rig.word(7), 1, by: 3, cpu), 1)
    // A sleep.
    guard case .blocked(let ticket) = rig.queue.armSleep(slot: 3, deadline: 10, now: { 0 }, change: change)
    else { return XCTFail() }
    XCTAssertTrue(rig.queue.finish(ticket, reason: .timeout, change: change))
    XCTAssertEqual(cpu.lendCalls, 0)
  }

  func testAThreadWaitingOnItsOwnWordLendsNothing() {
    let rig = Rig(threads: 8)
    let cpu = OneCPU()
    cpu.add(3, SchedClass.interactive, runnable: false)
    rig.wait(3, slot: 3, on: Rig.word(7), owner: 3, cpu)
    XCTAssertEqual(cpu.lendCalls, 0)
    XCTAssertEqual(rig.wake(Rig.word(7), 1, by: 3, cpu), 1)
    XCTAssertEqual(cpu.lendCalls, 0)
  }

  /// Two threads that wait for each other never hang the kernel.
  func testACycleOfWaitsSettles() {
    let rig = Rig(threads: 8)
    let ledger = Ledger(threads: 8, qos: SchedClass.utility)
    ledger.classes[2] = SchedClass.interactive
    rig.wait(1, slot: 1, on: Rig.word(7), owner: 2, ledger)
    rig.wait(2, slot: 2, on: Rig.word(9), owner: 1, ledger)
    XCTAssertEqual(ledger.lent[1], SchedClass.interactive)
    XCTAssertEqual(rig.wake(Rig.word(9), 1, by: 1, ledger), 1)
    XCTAssertEqual(ledger.lent[1], 0)
    XCTAssertEqual(rig.wake(Rig.word(7), 1, by: 2, ledger), 1)
    XCTAssertEqual(ledger.lent[2], 0)
  }

  func testStorageTheGraphCannotIndexIsRefused() {
    let state = UnsafeMutablePointer<WaitDonationState>.allocate(capacity: 1)
    let edges = UnsafeMutableBufferPointer<WaitPropagationSlot>.allocate(capacity: 8)
    edges.initialize(repeating: WaitPropagationSlot())
    let small = UnsafeMutableBufferPointer<Int>.allocate(capacity: 4)
    small.initialize(repeating: -1)
    let other = UnsafeMutableBufferPointer<Int>.allocate(capacity: 8)
    other.initialize(repeating: -1)
    let threads = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 8)
    threads.initialize(repeating: 0)
    defer {
      state.deallocate()
      edges.deallocate()
      small.deallocate()
      other.deallocate()
      threads.deallocate()
    }
    XCTAssertTrue(
      WaitDonation(state: state, edges: edges, waiterIndex: small, ownerIndex: other, threads: threads)
        == nil)
  }
}
