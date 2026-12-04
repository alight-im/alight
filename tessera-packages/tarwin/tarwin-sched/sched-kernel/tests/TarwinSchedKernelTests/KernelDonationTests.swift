import Foundation
import Synchronization
import TarwinSched
import TarwinSchedKernel
import TarwinTime
import XCTest

/// A value the threads of a one-processor world hand each other: they run
/// one at a time.
private final class Handoff<Value>: @unchecked Sendable {
  var value: Value?
}

final class KernelDonationTests: XCTestCase {
  private let millisecond: UInt64 = 1_000_000

  /// Sections 12.5 and 16.4: a caller lends its scheduling context to a
  /// parked receiver, which runs at once on it, in the caller's class, and
  /// the reply gives it back.
  func testCallRunsTheServerOnTheCallersContextAndTheReplyReturnsIt() {
    let world = HostWorld(cpus: 1)
    let parked = Handoff<BootstrapCPU.Receiver>()
    let lent = Handoff<BootstrapCPU.Donation>()
    let order = Mutex<[String]>([])
    let seen = Mutex<(servingClass: UInt8?, ownClass: UInt8?, ends: [KernelDirectEnd], replied: Bool)>(
      (nil, nil, [], false))
    let finished = Atomic<Bool>(false)
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      world.spawn(2, qos: SchedClass.background) { world in
        let wait = scheduler.direct { queue in
          parked.value = queue.waitForService(7, now: 0)
        }
        order.withLock { $0.append("serving") }
        let serving = scheduler.withRunQueue(0) { $0.runningEffectiveClass(now: scheduler.monotonic()) }
        let reply = scheduler.direct { queue in
          queue.reply(lent.value!, now: 0) {
            order.withLock { $0.append("reply") }
            return true
          }
        }
        // Runnable on its own again, in its own class.
        let own = scheduler.withRunQueue(0) { $0.runningEffectiveClass(now: scheduler.monotonic()) }
        seen.withLock {
          $0.servingClass = serving ?? nil
          $0.ownClass = own ?? nil
          $0.ends.append(wait?.1 ?? .cancelled)
          $0.replied = reply?.0 ?? false
        }
        finished.store(true, ordering: .relaxed)
      }
      while parked.value == nil {
        _ = scheduler.sleep(until: scheduler.monotonic() + 2 * millisecond)
      }
      let call = scheduler.direct { queue in
        lent.value = queue.call(7, waiting: parked.value!, now: 0) {
          order.withLock { $0.append("call") }
          return true
        }
      }
      order.withLock { $0.append("returned") }
      seen.withLock { $0.ends.append(call?.1 ?? .cancelled) }
      while !finished.load(ordering: .relaxed) {
        _ = scheduler.sleep(until: scheduler.monotonic() + 2 * millisecond)
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertEqual(order.withLock { $0 }, ["call", "serving", "reply", "returned"])
    let result = seen.withLock { $0 }
    XCTAssertEqual(result.servingClass, SchedClass.interactive)
    XCTAssertEqual(result.ownClass, SchedClass.background)
    XCTAssertEqual(result.ends, [.resumed, .resumed])
    XCTAssertTrue(result.replied)
  }

  /// A server that replies and waits in one operation serves call after
  /// call on the callers' context without running in between, and leaves
  /// that wait as it would leave the first.
  func testAServerThatRepliesAndWaitsServesTheNextCallWithoutRunningBetween() {
    let world = HostWorld(cpus: 1)
    let parked = Handoff<BootstrapCPU.Receiver>()
    let lent = Handoff<BootstrapCPU.Donation>()
    let order = Mutex<[String]>([])
    let seen = Mutex<(serverEnds: [KernelDirectEnd], callerEnds: [KernelDirectEnd], stale: Bool)>(
      ([], [], false))
    let finished = Atomic<Bool>(false)
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      world.spawn(2, qos: SchedClass.interactive) { world in
        var end = scheduler.direct { queue in
          parked.value = queue.waitForService(7, now: 0)
        }?.1
        while end == .resumed {
          order.withLock { $0.append("serving") }
          end = scheduler.direct { queue in
            let ended = queue.replyAndWait(lent.value!, now: 0) {
              order.withLock { $0.append("reply") }
              return true
            }
            if case .parked(let again) = ended { parked.value = again } else { parked.value = nil }
          }?.1
          seen.withLock { $0.serverEnds.append(end ?? .deadline) }
        }
        finished.store(true, ordering: .relaxed)
      }
      while parked.value == nil {
        _ = scheduler.sleep(until: scheduler.monotonic() + 2 * millisecond)
      }
      let first = parked.value!
      for _ in 0..<3 {
        let call = scheduler.direct { queue in
          lent.value = queue.call(7, waiting: parked.value!, now: 0) {
            order.withLock { $0.append("call") }
            return true
          }
        }
        order.withLock { $0.append("returned") }
        seen.withLock { $0.callerEnds.append(call?.1 ?? .cancelled) }
        // Time for the server to run, were it runnable.
        _ = scheduler.sleep(until: scheduler.monotonic() + 2 * millisecond)
      }
      _ = scheduler.direct { queue in
        // The token of the first wait was spent by the first call.
        let stale = queue.withdraw(first, now: 0, end: .cancelled)
        seen.withLock { $0.stale = stale }
        _ = queue.withdraw(parked.value!, now: 0, end: .cancelled)
      }
      while !finished.load(ordering: .relaxed) {
        _ = scheduler.sleep(until: scheduler.monotonic() + 2 * millisecond)
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertEqual(
      order.withLock { $0 },
      Array(repeating: ["call", "serving", "reply", "returned"], count: 3).flatMap { $0 })
    let result = seen.withLock { $0 }
    XCTAssertEqual(result.serverEnds, [.resumed, .resumed, .cancelled])
    XCTAssertEqual(result.callerEnds, [.resumed, .resumed, .resumed])
    XCTAssertFalse(result.stale)
  }

  /// Section 16.4: a receiver still parked at its deadline is taken out of
  /// its wait, not before the deadline; one told to stop leaves at once;
  /// a deadline already past is reported before the thread waits.
  func testAParkedReceiverLeavesAtItsDeadlineOrWhenCancelled() {
    let world = HostWorld(cpus: 1)
    let parked = Handoff<BootstrapCPU.Receiver>()
    let cancel = Handoff<BootstrapCPU.Receiver>()
    let seen = Mutex<[(KernelDirectEnd, Bool)]>([])
    let later = Mutex<(KernelSleepEnd, Bool)?>(nil)
    world.directExpired = { thread, queue in
      guard thread == 1, let wait = parked.value else { return }
      parked.value = nil
      _ = queue.withdraw(wait, now: 0, end: .deadline)
    }
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      var deadline = scheduler.monotonic() + 30 * millisecond
      var end = scheduler.direct(deadline: deadline, tolerance: .strict) { queue in
        parked.value = queue.waitForService(7, now: 0)
      }
      seen.withLock { $0.append((end?.1 ?? .resumed, scheduler.monotonic() >= deadline)) }

      world.spawn(2, qos: SchedClass.normal) { world in
        while cancel.value == nil {
          _ = scheduler.sleep(until: scheduler.monotonic() + 2 * millisecond)
        }
        _ = scheduler.direct { queue in
          _ = queue.withdraw(cancel.value!, now: 0, end: .cancelled)
        }
      }
      deadline = scheduler.monotonic() + 60_000 * millisecond
      end = scheduler.direct(deadline: deadline, tolerance: .strict) { queue in
        cancel.value = queue.waitForService(7, now: 0)
      }
      seen.withLock { $0.append((end?.1 ?? .resumed, scheduler.monotonic() < deadline)) }

      end = scheduler.direct(deadline: scheduler.monotonic(), tolerance: .strict) { queue in
        parked.value = queue.waitForService(7, now: 0)
      }
      seen.withLock { $0.append((end?.1 ?? .resumed, true)) }

      // The cancelled wait's timer is gone: it ends no later sleep early.
      deadline = scheduler.monotonic() + 30 * millisecond
      let slept = scheduler.sleep(until: deadline, tolerance: .strict)
      later.withLock { $0 = (slept, scheduler.monotonic() >= deadline) }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let ends = seen.withLock { $0 }
    XCTAssertEqual(ends.map(\.0), [.deadline, .cancelled, .deadline])
    XCTAssertTrue(ends.allSatisfy(\.1))
    let slept = later.withLock { $0 }
    XCTAssertEqual(slept?.0, .deadline)
    XCTAssertEqual(slept?.1, true)
  }

  /// A direct operation is not entered inside another, and a thread that
  /// gave nothing away keeps its processor through one.
  func testDirectIsNotNestedAndKeepsAThreadThatGaveNothingAway() {
    let world = HostWorld(cpus: 1)
    let seen = Mutex<(nested: Bool, running: UInt64, end: KernelDirectEnd?)>((true, 0, nil))
    world.boot { world in
      let scheduler = world.scheduler!
      let outcome = scheduler.direct { queue in
        let inner = scheduler.direct { _ in 0 }
        return (inner == nil, queue.running)
      }
      seen.withLock { $0 = (!(outcome?.0.0 ?? false), outcome?.0.1 ?? 0, outcome?.1) }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let result = seen.withLock { $0 }
    XCTAssertFalse(result.nested)
    XCTAssertEqual(result.running, 1)
    XCTAssertEqual(result.end, .resumed)
  }

  /// Section 12.9: a direct operation keeps preemption off while its body
  /// uses run queues without the scheduler lock. That time is inside the
  /// measured window, not an unmeasured gap between two lock holds.
  func testDirectBodyIsInsideTheMeasuredPreemptionWindow() {
    let world = HostWorld(cpus: 1)
    let lost: UInt64 = 5_000_000
    let result = Mutex<(count: UInt64, reported: [PreemptionWindow])>((0, []))
    world.boot { world in
      let scheduler = world.scheduler!
      let before = world.countedOverBudget
      let seen = world.windowsOverBudget.count
      _ = scheduler.direct { _ in world.loseTime(lost) }
      result.withLock {
        $0 = (
          world.countedOverBudget - before,
          Array(world.windowsOverBudget.dropFirst(seen))
        )
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let (count, reported) = result.withLock { $0 }
    XCTAssertGreaterThan(count, 0)
    XCTAssertTrue(
      reported.contains { $0.exitedAt - $0.enteredAt >= lost },
      "reported lengths: \(reported.map { $0.exitedAt - $0.enteredAt })")
  }

  /// The owner of an expired direct wait runs with preemption off while the
  /// scheduler lock is released. Its time is inside the timer window's
  /// section 12.9 measurement.
  func testDirectDeadlineExpiryIsInsideTheMeasuredPreemptionWindow() {
    let world = HostWorld(cpus: 1)
    let parked = Handoff<BootstrapCPU.Receiver>()
    let lost: UInt64 = 5_000_000
    let result = Mutex<(end: KernelDirectEnd?, count: UInt64, reported: [PreemptionWindow])>(
      (nil, 0, []))
    world.directExpired = { [weak world] thread, queue in
      guard thread == 1, let wait = parked.value else { return }
      parked.value = nil
      world?.loseTime(lost)
      _ = queue.withdraw(wait, now: 0, end: .deadline)
    }
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      let before = world.countedOverBudget
      let seen = world.windowsOverBudget.count
      let deadline = scheduler.monotonic() + millisecond
      let end = scheduler.direct(deadline: deadline, tolerance: .strict) { queue in
        parked.value = queue.waitForService(7, now: 0)
      }?.1
      result.withLock {
        $0 = (
          end, world.countedOverBudget - before,
          Array(world.windowsOverBudget.dropFirst(seen))
        )
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let (end, count, reported) = result.withLock { $0 }
    XCTAssertEqual(end, .deadline)
    XCTAssertGreaterThan(count, 0)
    XCTAssertTrue(reported.contains { $0.exitedAt - $0.enteredAt >= lost })
  }

  /// Section 12.2 rule 3: the owner of work runs at the highest class of
  /// the threads waiting on it, follows a waiter's reclassification, and
  /// returns to its own class when the wait ends.
  func testAnOwnerRunsAtItsWaitersClassUntilTheWaitEnds() {
    for cpus in [1, 2] {
      let world = HostWorld(cpus: cpus)
      let stop = Atomic<Bool>(false)
      let seen = Mutex<[[UInt8]]>([])
      let ended = Atomic<Bool>(true)
      world.boot { [millisecond] world in
        let scheduler = world.scheduler!
        for (thread, qos) in [(2, SchedClass.background), (3, SchedClass.initiated)]
          as [(UInt64, UInt8)]
        {
          world.spawn(thread, qos: qos) { world in
            while !stop.load(ordering: .relaxed) {
              _ = scheduler.sleep(until: scheduler.monotonic() + 2 * millisecond)
            }
          }
        }
        @Sendable func classes() -> [UInt8] {
          var found: [UInt8] = []
          for cpu in 0..<cpus {
            scheduler.withRunQueue(cpu) { queue in queue.forEachResidentEffectiveClass { found.append($0) } }
          }
          return found.sorted()
        }
        seen.withLock { $0.append(classes()) }
        scheduler.withPropagation { graph, own, inherit in
          _ = graph.begin(.mutex, waiter: 3, owner: 2, waiterClass: own(3)!, ownerClass: own(2)!)
          graph.forEachPropagationUpdate(from: 2, baseClass: own, body: inherit)
        }
        seen.withLock { $0.append(classes()) }
        _ = scheduler.reclassify(3, qos: SchedClass.utility)
        seen.withLock { $0.append(classes()) }
        scheduler.withPropagation { graph, own, inherit in
          _ = graph.end(.mutex, waiter: 3, owner: 2)
          graph.forEachPropagationUpdate(from: 2, baseClass: own, body: inherit)
        }
        seen.withLock { $0.append(classes()) }
        // A thread removed inside its wait stops lending.
        _ = scheduler.create(thread: 4, qos: SchedClass.interactive)
        scheduler.withPropagation { graph, own, inherit in
          _ = graph.begin(.mutex, waiter: 4, owner: 2, waiterClass: own(4)!, ownerClass: own(2)!)
          graph.forEachPropagationUpdate(from: 2, baseClass: own, body: inherit)
        }
        seen.withLock { $0.append(classes()) }
        _ = scheduler.remove(4)
        seen.withLock { $0.append(classes()) }
        scheduler.withPropagation { graph, _, _ in
          ended.store(graph.end(.mutex, waiter: 4, owner: 2), ordering: .relaxed)
        }
        stop.store(true, ordering: .relaxed)
        world.done.signal()
      }
      XCTAssertTrue(world.finish())
      let b = SchedClass.background, u = SchedClass.utility
      let i = SchedClass.initiated, top = SchedClass.interactive
      XCTAssertEqual(
        seen.withLock { $0 },
        [
          [b, i, top], [i, i, top], [u, u, top], [b, u, top], [u, top, top, top], [b, u, top],
        ])
      XCTAssertFalse(ended.load(ordering: .relaxed))
    }
  }
}
