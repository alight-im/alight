import TarwinGPUDonation
import TarwinSched
import TarwinSync
import TarwinWaitDonation
import XCTest

/// Tarwin §22.4: fence waits propagate the waiter's QoS to the driver's
/// completion handling threads.
final class FenceDonationTests: XCTestCase {
  func testAFenceWaitRaisesTheCompletionThreadUntilTheWaitEnds() {
    let rig = Rig(threads: 8)
    let cpu = OneCPU()
    cpu.add(1, SchedClass.background)  // the driver's completion thread
    cpu.add(2, SchedClass.normal)
    XCTAssertEqual(rig.add(1, group: 9, cpu), .registered)
    XCTAssertEqual(cpu.running, 2)

    // An interactive client waits on a fence of the driver's group.
    rig.donate(100, group: 9, SchedClass.interactive, cpu)
    XCTAssertEqual(cpu.running, 1, "the completion thread runs ahead of the default thread")

    rig.donate(100, group: 9, 0, cpu)
    XCTAssertEqual(cpu.running, 2, "the completion thread is in its own class again")
  }

  func testTheHighestWaitOfTheGroupDecidesAndTheRestCountWhenItEnds() {
    let rig = Rig(threads: 8)
    let ledger = Ledger(threads: 8, qos: SchedClass.background)
    rig.add(1, group: 9, ledger)
    rig.donate(100, group: 9, SchedClass.utility, ledger)
    rig.donate(101, group: 9, SchedClass.interactive, ledger)
    rig.donate(102, group: 9, SchedClass.normal, ledger)
    XCTAssertEqual(ledger.lent[1], SchedClass.interactive)
    rig.donate(101, group: 9, 0, ledger)
    XCTAssertEqual(ledger.lent[1], SchedClass.normal)
    // One fence's highest waiter left and a lower one remains.
    rig.donate(102, group: 9, SchedClass.background, ledger)
    XCTAssertEqual(ledger.lent[1], SchedClass.utility)
    rig.donate(100, group: 9, 0, ledger)
    XCTAssertEqual(ledger.lent[1], 0, "a waiter of the thread's own class lends nothing")
    rig.donate(102, group: 9, 0, ledger)
    XCTAssertEqual(ledger.lent[1], 0)
    XCTAssertEqual(rig.fences.dropped, 0)
  }

  func testOnlyTheThreadsOfTheFencesGroupAreRaised() {
    let rig = Rig(threads: 8)
    let ledger = Ledger(threads: 8, qos: SchedClass.utility)
    rig.add(1, group: 9, ledger)
    rig.add(2, group: 9, ledger)
    rig.add(3, group: 10, ledger)
    rig.donate(100, group: 9, SchedClass.initiated, ledger)
    XCTAssertEqual(ledger.lent[1], SchedClass.initiated)
    XCTAssertEqual(ledger.lent[2], SchedClass.initiated)
    XCTAssertEqual(ledger.lent[3], 0)
    XCTAssertEqual(ledger.lent[4], 0, "a thread nobody registered is never raised")
    // The fence keeps the group it was first reported under.
    rig.donate(100, group: 10, 0, ledger)
    XCTAssertEqual(ledger.lent[1], 0)
    XCTAssertEqual(ledger.lent[3], 0)
  }

  func testAThreadRegisteredDuringAWaitIsRaisedAndOneRemovedIsLowered() {
    let rig = Rig(threads: 8)
    let ledger = Ledger(threads: 8, qos: SchedClass.utility)
    rig.donate(100, group: 9, SchedClass.interactive, ledger)
    XCTAssertEqual(rig.add(1, group: 9, ledger), .registered)
    XCTAssertEqual(ledger.lent[1], SchedClass.interactive)
    XCTAssertEqual(rig.add(1, group: 9, ledger), .registered, "registering twice changes nothing")
    XCTAssertEqual(rig.add(1, group: 10, ledger), .elsewhere)
    XCTAssertTrue(rig.remove(1, ledger))
    XCTAssertEqual(ledger.lent[1], 0)
    XCTAssertFalse(rig.remove(1, ledger))
    // The wait is still there for the next thread.
    rig.add(2, group: 9, ledger)
    XCTAssertEqual(ledger.lent[2], SchedClass.interactive)
  }

  func testAWaitNeverLowersAThreadAndADeadlineWaiterLendsTheInteractiveClass() {
    let rig = Rig(threads: 8)
    let ledger = Ledger(threads: 8, qos: SchedClass.initiated)
    rig.add(1, group: 9, ledger)
    rig.donate(100, group: 9, SchedClass.utility, ledger)
    XCTAssertEqual(ledger.lent[1], 0)
    rig.donate(100, group: 9, SchedClass.idle, ledger)
    XCTAssertEqual(ledger.lent[1], 0)
    rig.donate(100, group: 9, SchedClass.deadline, ledger)
    XCTAssertEqual(ledger.lent[1], SchedClass.interactive)
    rig.fences.donate(fence: 100, group: 9, priority: .max, graph: rig.graph, scheduler: ledger)
    XCTAssertEqual(ledger.lent[1], SchedClass.interactive)
  }

  /// §12.2 rule 3: the loan goes on through whatever the completion thread
  /// itself waits for.
  func testACompletionThreadBlockedOnALockLendsTheFloorToItsHolder() {
    let rig = Rig(threads: 8)
    let ledger = Ledger(threads: 8, qos: SchedClass.background)
    rig.add(1, group: 9, ledger)
    rig.begin(waiter: 1, owner: 2, ledger)
    XCTAssertEqual(ledger.lent[2], 0)
    rig.donate(100, group: 9, SchedClass.interactive, ledger)
    XCTAssertEqual(ledger.lent[1], SchedClass.interactive)
    XCTAssertEqual(ledger.lent[2], SchedClass.interactive, "the lock's holder is raised too")
    rig.donate(100, group: 9, 0, ledger)
    XCTAssertEqual(ledger.lent[1], 0)
    XCTAssertEqual(ledger.lent[2], 0)
  }

  func testALockHandoverKeepsWhatAFenceLends() {
    let rig = Rig(threads: 8)
    let ledger = Ledger(threads: 8, qos: SchedClass.background)
    ledger.classes[3] = SchedClass.interactive
    rig.add(1, group: 9, ledger)
    rig.donate(100, group: 9, SchedClass.normal, ledger)
    XCTAssertEqual(ledger.lent[1], SchedClass.normal)
    // An interactive thread waits for a lock the completion thread holds.
    rig.begin(waiter: 3, owner: 1, ledger)
    XCTAssertEqual(ledger.lent[1], SchedClass.interactive)
    rig.end(waiter: 3, owner: 1, ledger)
    XCTAssertEqual(ledger.lent[1], SchedClass.normal, "the fence's loan outlives the lock's")
    // And the other way round.
    rig.begin(waiter: 3, owner: 1, ledger)
    rig.donate(100, group: 9, 0, ledger)
    XCTAssertEqual(ledger.lent[1], SchedClass.interactive)
    rig.end(waiter: 3, owner: 1, ledger)
    XCTAssertEqual(ledger.lent[1], 0)
  }

  func testATornDownGroupLowersItsThreadsAndFreesItsRecords() {
    let rig = Rig(threads: 8, fences: 4, groups: 2, workers: 4)
    let ledger = Ledger(threads: 8, qos: SchedClass.background)
    for round in 0..<50 {
      let group = UInt64(1000 + round)
      rig.add(1, group: group, ledger)
      rig.add(2, group: group, ledger)
      rig.donate(UInt64(round), group: group, SchedClass.normal, ledger)
      XCTAssertEqual(ledger.lent[2], SchedClass.normal)
      // The fence pool ends the waits of a revoked slot before the teardown
      // drops its threads; either order leaves nothing behind.
      if round & 1 == 0 { rig.donate(UInt64(round), group: group, 0, ledger) }
      rig.fences.removeGroup(group, graph: rig.graph, scheduler: ledger)
      XCTAssertEqual(ledger.lent[1], 0)
      XCTAssertEqual(ledger.lent[2], 0)
      XCTAssertEqual(rig.fences.floor(of: 1), 0)
      if round & 1 == 1 { rig.donate(UInt64(round), group: group, 0, ledger) }
    }
    XCTAssertEqual(rig.fences.dropped, 0)
  }

  func testAFullTableRefusesAndCountsInsteadOfLendingWrongly() {
    let rig = Rig(threads: 16, fences: 2, groups: 2, workers: 16)
    let ledger = Ledger(threads: 16, qos: SchedClass.background)
    for thread in 1...UInt64(FenceDonation.workersPerGroup) {
      XCTAssertEqual(rig.add(thread, group: 9, ledger), .registered)
    }
    XCTAssertEqual(rig.add(12, group: 9, ledger), .full)
    rig.donate(100, group: 9, SchedClass.normal, ledger)
    rig.donate(101, group: 9, SchedClass.normal, ledger)
    rig.donate(102, group: 9, SchedClass.interactive, ledger)
    XCTAssertEqual(rig.fences.dropped, 1)
    XCTAssertEqual(ledger.lent[1], SchedClass.normal)
    // The fence that was not recorded ends its wait: nothing is lowered.
    rig.donate(102, group: 9, 0, ledger)
    XCTAssertEqual(ledger.lent[1], SchedClass.normal)
    // No group record is free for a third group.
    XCTAssertEqual(rig.add(13, group: 10, ledger), .registered)
    XCTAssertEqual(rig.add(14, group: 11, ledger), .full)
    rig.donate(100, group: 9, 0, ledger)
    rig.donate(101, group: 9, 0, ledger)
    XCTAssertEqual(ledger.lent[1], 0)
    rig.donate(103, group: 9, SchedClass.interactive, ledger)
    XCTAssertEqual(ledger.lent[8], SchedClass.interactive)
  }

  /// Random waits, registrations, removals and lock waits against a model
  /// that recomputes every thread's class from scratch.
  func testRandomizedAgainstAReferenceModel() {
    var seed: UInt64 = 0x1234_5678_9abc_def1
    func random(_ bound: Int) -> Int {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((seed >> 33) % UInt64(bound))
    }
    let threads = 24
    let rig = Rig(threads: threads, fences: 32, groups: 8, workers: 24)
    let ledger = Ledger(threads: threads, qos: SchedClass.background)
    for thread in 1...threads { ledger.classes[thread] = UInt8(1 + random(5)) }
    var fenceGroup: [UInt64: UInt64] = [:]
    var fenceLent: [UInt64: UInt8] = [:]
    var worker: [Int: UInt64] = [:]
    var waitsFor: [Int: Int] = [:]

    func expected(_ thread: Int) -> UInt8 {
      // What a thread carries: its class, its floor, and what reaches it.
      var carried = [UInt8](repeating: 0, count: threads + 1)
      for t in 1...threads {
        var floor = UInt8(0)
        if let group = worker[t] {
          for (fence, lent) in fenceLent where fenceGroup[fence] == group { floor = max(floor, lent) }
        }
        carried[t] = max(ledger.classes[t], floor)
      }
      var changed = true
      while changed {
        changed = false
        for (waiter, owner) in waitsFor where carried[waiter] > carried[owner] {
          carried[owner] = carried[waiter]
          changed = true
        }
      }
      return carried[thread] > ledger.classes[thread] ? carried[thread] : 0
    }

    for step in 0..<6_000 {
      switch random(6) {
      case 0, 1:
        let fence = UInt64(1 + random(24))
        let priority = UInt8(random(7))
        let group = fenceGroup[fence] ?? UInt64(1 + random(6))
        rig.donate(fence, group: group, priority, ledger)
        let lent = priority == 0 ? 0 : min(priority, SchedClass.interactive)
        if lent == 0 {
          fenceGroup[fence] = nil
          fenceLent[fence] = nil
        } else {
          fenceGroup[fence] = group
          fenceLent[fence] = lent
        }
      case 2:
        let thread = 1 + random(threads)
        let group = UInt64(1 + random(6))
        let outcome = rig.add(UInt64(thread), group: group, ledger)
        if let held = worker[thread] {
          XCTAssertEqual(outcome, held == group ? .registered : .elsewhere)
        } else if worker.values.filter({ $0 == group }).count >= FenceDonation.workersPerGroup {
          XCTAssertEqual(outcome, .full)
        } else {
          XCTAssertEqual(outcome, .registered)
          worker[thread] = group
        }
      case 3:
        let thread = 1 + random(threads)
        XCTAssertEqual(rig.remove(UInt64(thread), ledger), worker[thread] != nil)
        worker[thread] = nil
      case 4:
        let waiter = 1 + random(threads)
        let owner = 1 + random(threads)
        // Chains only: the model's fixed point is the graph's on any shape,
        // and a wait for a thread that itself waits for the waiter is a
        // deadlock no kernel wait produces.
        var at = owner
        var loops = false
        while let next = waitsFor[at] {
          if next == waiter { loops = true }
          at = next
        }
        if waitsFor[waiter] == nil, waiter != owner, !loops {
          rig.begin(waiter: UInt64(waiter), owner: UInt64(owner), ledger)
          waitsFor[waiter] = owner
        }
      default:
        if let (waiter, owner) = waitsFor.randomElement() {
          rig.end(waiter: UInt64(waiter), owner: UInt64(owner), ledger)
          waitsFor[waiter] = nil
        }
      }
      for thread in 1...threads {
        XCTAssertEqual(ledger.lent[thread], expected(thread), "thread \(thread) at step \(step)")
      }
      if ledger.lent.indices.contains(where: { $0 > 0 && ledger.lent[$0] != expected($0) }) {
        return
      }
    }
    XCTAssertEqual(rig.fences.dropped, 0)
  }
}
