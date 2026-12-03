import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinSync
import TarwinSyscall
import XCTest

/// Thread.yield, Thread.sleep, Thread.tlsBase and Thread.setTlsBase over the
/// kernel task context, for one call of the thread on wait slot `slot`.
func controlCalls(
  _ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: UInt64 = 0, slot: Int = 0
) -> ThreadControlCalls<Tasks> {
  ThreadControlCalls(context: host.taskContext(process, thread: thread, slot: slot))
}

private func cpuNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

final class ThreadControlTests: XCTestCase {
  private func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

  /// A started thread of `process` running on wait slot `slot`: its handle
  /// and koid.
  private func started(
    _ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, slot: Int
  ) -> (name: UInt64, koid: UInt64) {
    var kernel = threadCalls(host, process)
    let made = kernel.call(TarwinCall.threadCreate, launchWords())
    XCTAssertEqual(made.status, 0)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadStart, [made.first])), 0)
    let koid = host.object(made.first, of: process).pointee.koid
    host.run(koid, on: slot)
    return (made.first, koid)
  }

  /// Tarwin §11.3: Thread.sleep returns once the monotonic clock has
  /// reached the deadline, and at once when it already has.
  func testSleepLastsUntilItsDeadline() {
    let host = Host(events: 4)
    let process = host.process(handles: 8)
    var kernel = controlCalls(host, process)
    let deadline = now() + 30_000_000
    XCTAssertEqual(kernel.call(TarwinCall.threadSleep, [deadline]).status, 0)
    XCTAssertGreaterThanOrEqual(now(), deadline)

    XCTAssertEqual(kernel.call(TarwinCall.threadSleep, [now() - 1]).status, 0)
    XCTAssertEqual(kernel.call(TarwinCall.threadSleep, [0]).status, 0)
    XCTAssertFalse(host.isBlocked(0))
    // The thread's slot is free again: an ordinary wait still works.
    var objects = calls(host, process)
    let event = objects.call(TarwinCall.eventCreate, [0]).first
    XCTAssertEqual(
      objects.call(TarwinCall.objectWait, [event, UInt64(TarwinSignal.signaled), now() + 1_000_000]).status,
      timedOut)
  }

  /// Tarwin §11.5: a killed thread reaches the stop gate whatever it sleeps
  /// in. Thread.kill ends a Thread.sleep, a Sync.wait and an Object.wait with
  /// Cancelled, and the other sleepers stay asleep.
  func testKillingASleepingThreadCancelsItsWait() {
    let host = Host(events: 4, threadObjects: 8)
    let process = host.process(handles: 32, threads: 8)
    var kernel = threadCalls(host, process)
    var objects = calls(host, process)
    let event = objects.call(TarwinCall.eventCreate, [0]).first
    let word = Host.userBase + 64
    let bystander = Running {
      var kernel = calls(host, process, thread: 7)
      return kernel.call(TarwinCall.syncWait32, [word, 0, .max])
    }
    waitUntil { host.isBlocked(7) }

    let sleeps: [(Int, (UInt64, Int) -> CallResult)] = [
      (1, { thread, slot in
        var kernel = controlCalls(host, process, thread: thread, slot: slot)
        return kernel.call(TarwinCall.threadSleep, [.max])
      }),
      (2, { _, slot in
        var kernel = calls(host, process, thread: slot)
        return kernel.call(TarwinCall.syncWait32, [word, 0, .max])
      }),
      (3, { _, slot in
        var kernel = calls(host, process, thread: slot)
        return kernel.call(TarwinCall.objectWait, [event, UInt64(TarwinSignal.signaled), .max])
      }),
    ]
    for (slot, sleep) in sleeps {
      let thread = started(host, process, slot: slot)
      let sleeper = Running { sleep(thread.koid, slot) }
      waitUntil { host.isBlocked(slot) }
      XCTAssertEqual(code(kernel.call(TarwinCall.threadKill, [thread.name])), 0)
      guard let ended = sleeper.result() else { return }
      XCTAssertEqual(ended.status, cancelled, "slot \(slot)")
      XCTAssertEqual(host.tasks.pointee.gate(thread: thread.koid, of: process), .stop)
      XCTAssertTrue(host.isBlocked(7))
    }
    // Nothing of the cancelled waits is left queued: the word's one
    // remaining sleeper is the bystander.
    XCTAssertEqual(objects.call(TarwinCall.syncWake, [word, 8]).first, 1)
    XCTAssertEqual(bystander.result()?.status, 0)
  }

  /// A thread told to stop before it has gone to sleep does not sleep: the
  /// stop is not lost between its last check and its sleep.
  func testAThreadToldToStopDoesNotSleep() {
    let host = Host(events: 4, threadObjects: 4)
    let process = host.process(handles: 16)
    var kernel = threadCalls(host, process)
    let thread = started(host, process, slot: 1)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadKill, [thread.name])), 0)
    let sleeper = Running {
      var kernel = controlCalls(host, process, thread: thread.koid, slot: 1)
      return kernel.call(TarwinCall.threadSleep, [.max])
    }
    XCTAssertEqual(sleeper.result()?.status, cancelled)
  }

  /// A process that exits stops its threads asleep in the kernel too.
  func testAnExitingProcessWakesItsSleepingThreads() {
    let host = Host(events: 4, threadObjects: 4)
    let process = host.process(handles: 16)
    let caller = started(host, process, slot: 0)
    let other = started(host, process, slot: 1)
    let sleeper = Running {
      var kernel = controlCalls(host, process, thread: other.koid, slot: 1)
      return kernel.call(TarwinCall.threadSleep, [.max])
    }
    waitUntil { host.isBlocked(1) }
    var tasks = taskCalls(host, process, thread: caller.koid)
    _ = tasks.call(TarwinCall.processExit, [3])
    XCTAssertEqual(sleeper.result()?.status, cancelled)
    XCTAssertEqual(host.tasks.pointee.gate(thread: other.koid, of: process), .stop)
  }

  /// The timer ends a sleep by its ticket, without knowing which call made
  /// it, and a timer that fires after its sleep is over does nothing to the
  /// thread's next wait, in the same table or the other.
  func testALateTimerEndsNothing() {
    let host = Host(events: 4)
    let process = host.process(handles: 8)
    var objects = calls(host, process)
    let event = objects.call(TarwinCall.eventCreate, [0]).first
    let word = Host.userBase + 128

    var old: [SleepTicket] = []
    let waits: [() -> CallResult] = [
      {
        var kernel = controlCalls(host, process, slot: 1)
        return kernel.call(TarwinCall.threadSleep, [.max])
      },
      {
        var kernel = calls(host, process, thread: 1)
        return kernel.call(TarwinCall.objectWait, [event, UInt64(TarwinSignal.signaled), .max])
      },
      {
        var kernel = calls(host, process, thread: 1)
        return kernel.call(TarwinCall.syncWait32, [word, 0, .max])
      },
      {
        var kernel = controlCalls(host, process, slot: 1)
        return kernel.call(TarwinCall.threadSleep, [.max])
      },
    ]
    for (index, wait) in waits.enumerated() {
      let sleeper = Running(wait)
      waitUntil { host.isBlocked(1) }
      guard let ticket = host.blockedTicket(1) else { return XCTFail("no ticket") }
      for stale in old { XCTAssertFalse(host.fire(stale)) }
      XCTAssertTrue(host.isBlocked(1))
      XCTAssertTrue(host.fire(ticket))
      guard let ended = sleeper.result() else { return }
      // A sleep that reaches its deadline succeeded; a wait timed out.
      XCTAssertEqual(ended.status, index == 0 || index == 3 ? 0 : timedOut, "wait \(index)")
      XCTAssertFalse(host.fire(ticket))
      old.append(ticket)
    }
    // Interrupting a thread that is not asleep finds nothing.
    XCTAssertFalse(host.space.pointee.interrupt(slot: 1, machine: host.machine(1)))
    XCTAssertFalse(host.space.pointee.interrupt(slot: host.threadCount, machine: host.machine(0)))
  }

  /// Tarwin §11.3 rule 4: the thread pointer is per thread, and the call
  /// refuses a value the register cannot return to user mode with.
  func testTheThreadPointerIsPerThread() {
    let host = Host(events: 4)
    let process = host.process(handles: 8)
    var first = controlCalls(host, process, slot: 0)
    var second = controlCalls(host, process, slot: 1)
    XCTAssertEqual(first.call(TarwinCall.threadSetTlsBase, [0x6000_0100]).status, 0)
    XCTAssertEqual(second.call(TarwinCall.threadSetTlsBase, [0x6000_0200]).status, 0)
    XCTAssertEqual(first.call(TarwinCall.threadTlsBase, []).first, 0x6000_0100)
    XCTAssertEqual(second.call(TarwinCall.threadTlsBase, []).first, 0x6000_0200)

    let outside = host.machine(0).userRange.upperBound
    XCTAssertEqual(code(first.call(TarwinCall.threadSetTlsBase, [outside])), 1)
    XCTAssertEqual(code(first.call(TarwinCall.threadSetTlsBase, [.max])), 1)
    XCTAssertEqual(first.call(TarwinCall.threadTlsBase, []).first, 0x6000_0100)
    XCTAssertEqual(first.call(TarwinCall.threadSetTlsBase, [0]).status, 0)
    XCTAssertEqual(first.call(TarwinCall.threadTlsBase, []).first, 0)
    XCTAssertEqual(second.call(TarwinCall.threadTlsBase, []).first, 0x6000_0200)
  }

  func testYieldReachesTheScheduler() {
    let host = Host(events: 4)
    let process = host.process(handles: 8)
    var kernel = controlCalls(host, process)
    let before = host.yields
    XCTAssertEqual(kernel.call(TarwinCall.threadYield, []).status, 0)
    XCTAssertEqual(kernel.call(TarwinCall.threadYield, []).status, 0)
    XCTAssertEqual(host.yields, before + 2)
  }

  /// Going to sleep, being timed out and being interrupted cost the same
  /// beside 1,000 and 100,000 other sleeping threads: each is found by its
  /// own slot and ticket, never by a walk of the sleepers.
  func testSleepExpiryAndInterruptBesideManySleepersBenchmark() {
    var costs: [Double] = []
    for live in [1_000, 100_000] {
      let host = Host(events: 4, threads: live + 2)
      let process = host.process(handles: 8)
      var kernel = controlCalls(host, process, slot: 1)
      for slot in 2..<live + 2 {
        guard
          case .blocked = host.space.pointee.addressWaits.pointee.armSleep(
            slot: slot, deadline: .max, now: { 0 }, change: { _ in })
        else { return XCTFail("sleeper \(slot)") }
      }
      let rounds = 20_000
      var best = UInt64.max
      for _ in 0..<5 {
        let start = cpuNanoseconds()
        for round in 0..<rounds {
          // The whole call: queue, park, and the timer or a stop on
          // alternate rounds ending it.
          host.endsSleepsAtOnce = round & 1 == 0 ? .timeout : .cancelled
          let status = kernel.call(TarwinCall.threadSleep, [.max]).status
          if (status == 0) != (round & 1 == 0) { return XCTFail("round \(round): \(status)") }
        }
        best = min(best, cpuNanoseconds() - start)
      }
      costs.append(Double(best) / Double(rounds))
      print("ThreadControlTests.sleepAndEnd beside \(live) sleepers: \(costs.last!) ns per sleep")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }
}
