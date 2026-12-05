import Foundation
import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinKernelCalls
import TarwinObject
import TarwinSched
import TarwinSyscall
import XCTest

typealias Timers = KernelTimerContext<Host.Machine>

/// One completion as user memory holds it.
struct TimerTaken: Equatable {
  var key: UInt64
  var error: UInt32
  var count: UInt64
}

/// One thread's timer and port calls, through the providers a kernel
/// composes over its contexts.
struct TimerKernel {
  let host: Host
  let thread: Int
  var kernel: PortKernel
  var context: Timers
  var calls: TimerCalls<Timers>

  init(_ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: Int = 0) {
    self.host = host
    self.thread = thread
    kernel = PortKernel(host, process, thread: thread)
    context = Timers(
      calls: host.context(process, thread: thread), timers: UnsafePointer(host.timers),
      ports: UnsafePointer(host.ports))
    calls = TimerCalls(context: context)
  }

  mutating func timer(clock: TimerClock = .monotonic, file: StaticString = #filePath, line: UInt = #line)
    -> UInt64
  {
    let made = calls.call(TarwinCall.timerCreate, [clock.rawValue])
    XCTAssertEqual(made.status, 0, file: file, line: line)
    return made.first
  }

  mutating func set(
    _ timer: UInt64, at deadline: UInt64, port: UInt64, key: UInt64, wake: Bool = false
  ) -> UInt64 {
    calls.call(TarwinCall.timerSet, [timer, deadline, 0, wake ? 1 : 0, port, key]).status
  }

  mutating func setPeriodic(
    _ timer: UInt64, at first: UInt64, every period: UInt64, port: UInt64, key: UInt64
  ) -> UInt64 {
    calls.call(TarwinCall.timerSetPeriodic, [timer, first, period, 0, 0, port, key]).status
  }

  /// True when an arming was withdrawn.
  mutating func cancel(_ timer: UInt64, file: StaticString = #filePath, line: UInt = #line) -> Bool {
    let result = calls.call(TarwinCall.timerCancel, [timer])
    XCTAssertEqual(result.status, 0, file: file, line: line)
    return result.first != 0
  }

  /// Fire every shard, as each CPU's timer interrupt does for its own.
  func fire() {
    for shard in 0..<host.timers.pointee.shardCount { context.fire(shard: shard) }
  }

  mutating func take(_ port: UInt64, max: Int = 4) -> [TimerTaken] {
    let at = thread * 64 + 8
    let address = Host.userBase + UInt64(at * 8)
    let result = kernel.call(TarwinCall.portWait, [port, address, UInt64(max), 0])
    guard result.status == 0 else { return [] }
    return (0..<Int(result.first)).map {
      TimerTaken(
        key: host.words[at + $0 * 8],
        error: UInt32(truncatingIfNeeded: host.words[at + $0 * 8 + 1]),
        count: host.words[at + $0 * 8 + 4])
    }
  }
}

private func status(_ code: UInt32) -> UInt64 { syscallStatus(code, 1) }

final class TimerSpaceTests: XCTestCase {
  /// Tarwin §17.2: a timer armed for a deadline completes on its port when
  /// the deadline is reached, not before, and once.
  func testATimerFiresAtItsDeadlineOnItsPort() {
    let host = Host(channels: 1)
    host.manualClock.store(1000, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    let timer = kernel.timer()
    XCTAssertEqual(host.timers.pointee.timerCount, 1)
    XCTAssertEqual(kernel.set(timer, at: 5000, port: port, key: 9), 0)
    host.manualClock.store(4999, ordering: .relaxed)
    kernel.fire()
    XCTAssertEqual(kernel.take(port), [])
    host.manualClock.store(5000, ordering: .relaxed)
    kernel.fire()
    XCTAssertEqual(kernel.take(port), [TimerTaken(key: 9, error: 0, count: 1)])
    host.manualClock.store(9000, ordering: .relaxed)
    kernel.fire()
    XCTAssertEqual(kernel.take(port), [])
  }

  /// §17.2 rule 1 with TS-148: over the native call path the calling
  /// thread's class caps the slack a timer may carry, exactly as over the
  /// hosted one — a UserInteractive thread's stated 50 ms coalesces within
  /// at most 1 ms, and a machine that knows no class applies no cap.
  func testTheCallingThreadClassCapsTimerSlack() {
    let host = Host(channels: 1)
    host.manualClock.store(1_000, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    let timer = kernel.timer()
    let deadline: UInt64 = 1_000_000_000
    // No class known: the stated slack stands.
    XCTAssertEqual(
      kernel.calls.call(TarwinCall.timerSet, [timer, deadline, 50_000_000, 0, port, 7]).status, 0)
    func earliest() -> UInt64? {
      var result: UInt64?
      for shard in 0..<host.timers.pointee.shardCount {
        if let end = host.timers.pointee.nextDeadline(shard: shard) {
          result = min(result ?? .max, end)
        }
      }
      return result
    }
    XCTAssertEqual(earliest(), deadline + 50_000_000)
    // UserInteractive: the window closes at most 1 ms past the deadline.
    host.schedulingClass.store(Int(SchedClass.interactive), ordering: .relaxed)
    XCTAssertEqual(
      kernel.calls.call(TarwinCall.timerSet, [timer, deadline, 50_000_000, 0, port, 7]).status, 0)
    XCTAssertEqual(earliest(), deadline + 1_000_000)
  }

  /// A thread asleep in `Port.wait` is woken by the timer's completion.
  func testAFiringTimerWakesAPortWaiter() {
    let host = Host(channels: 1)
    let process = host.process(handles: 16)
    var kernel = TimerKernel(host, process)
    let port = kernel.kernel.create()
    let timer = kernel.timer()
    let soon = DispatchTime.now().uptimeNanoseconds + 20_000_000
    XCTAssertEqual(kernel.set(timer, at: soon, port: port, key: 3), 0)
    let sleeper = Running { () -> [UInt64] in
      var mine = PortKernel(host, process, thread: 1)
      return mine.take(port, deadline: .max).packets.map(\.key)
    }
    let ticker = kernel
    waitUntil {
      ticker.fire()
      return host.timers.pointee.nextDeadline(shard: 0) == nil
    }
    XCTAssertEqual(sleeper.result(), [3])
  }

  /// The shard's deadline is what its CPU programs: it follows the earliest
  /// arming, and the machine is told when it moves sooner, never when it
  /// moves later.
  func testTheShardDeadlineFollowsTheEarliestArming() {
    let host = Host(channels: 1, timerShards: 1)
    host.manualClock.store(1000, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    let late = kernel.timer()
    let early = kernel.timer()
    XCTAssertNil(host.timers.pointee.nextDeadline(shard: 0))
    XCTAssertEqual(kernel.set(late, at: 9000, port: port, key: 1), 0)
    XCTAssertEqual(host.timers.pointee.nextDeadline(shard: 0), 9000)
    XCTAssertEqual(host.timerPrograms.map(\.deadline), [9000])
    XCTAssertEqual(kernel.set(early, at: 3000, port: port, key: 2), 0)
    XCTAssertEqual(host.timers.pointee.nextDeadline(shard: 0), 3000)
    XCTAssertEqual(host.timerPrograms.map(\.deadline), [9000, 3000])
    XCTAssertTrue(kernel.cancel(early))
    XCTAssertEqual(host.timers.pointee.nextDeadline(shard: 0), 9000)
    XCTAssertEqual(host.timerPrograms.count, 2)
    host.manualClock.store(9000, ordering: .relaxed)
    XCTAssertNil(kernel.context.fire(shard: 0))
    XCTAssertEqual(kernel.take(port).map(\.key), [2, 1])
  }

  /// Timers made on different CPUs live in different shards, each fired
  /// alone.
  func testTimersOfDifferentCpusFireFromTheirOwnShards() {
    let host = Host(channels: 1, timerShards: 2)
    host.manualClock.store(1000, ordering: .relaxed)
    let process = host.process(handles: 16)
    var first = TimerKernel(host, process, thread: 0)
    var second = TimerKernel(host, process, thread: 1)
    let port = first.kernel.create()
    let a = first.timer()
    let b = second.timer()
    XCTAssertEqual(first.set(a, at: 2000, port: port, key: 1), 0)
    XCTAssertEqual(second.set(b, at: 2000, port: port, key: 2), 0)
    XCTAssertEqual(host.timers.pointee.nextDeadline(shard: 0), 2000)
    XCTAssertEqual(host.timers.pointee.nextDeadline(shard: 1), 2000)
    host.manualClock.store(2000, ordering: .relaxed)
    first.context.fire(shard: 1)
    XCTAssertEqual(first.take(port).map(\.key), [2])
    first.context.fire(shard: 0)
    XCTAssertEqual(first.take(port).map(\.key), [1])
    // Either thread reaches either timer: the name finds the shard.
    XCTAssertEqual(first.set(b, at: 3000, port: port, key: 3), 0)
    XCTAssertEqual(host.timers.pointee.nextDeadline(shard: 1), 3000)
    XCTAssertTrue(second.cancel(b))
    XCTAssertFalse(second.cancel(a))
  }

  /// A CPU that makes more timers than its shard holds fills the other
  /// shards: the whole pool is usable from one CPU, and a destroyed timer
  /// gives its place back.
  func testOneCpuCanUseTheWholePool() {
    let host = Host(channels: 1, timers: 4, timerShards: 2, timersPerShard: 2)
    host.manualClock.store(1000, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    for round in 0..<10 {
      let timers = (0..<4).map { _ in kernel.timer() }
      XCTAssertEqual(kernel.calls.call(TarwinCall.timerCreate, [0]).status, status(33))
      for (index, timer) in timers.enumerated() {
        XCTAssertEqual(kernel.set(timer, at: 2000, port: port, key: UInt64(index)), 0)
      }
      XCTAssertEqual(host.timers.pointee.nextDeadline(shard: 0), 2000)
      XCTAssertEqual(host.timers.pointee.nextDeadline(shard: 1), 2000)
      host.manualClock.store(2000, ordering: .relaxed)
      kernel.fire()
      XCTAssertEqual(Set(kernel.take(port).map(\.key)), [0, 1, 2, 3], "round \(round)")
      host.manualClock.store(1000, ordering: .relaxed)
      for timer in timers { kernel.kernel.close(timer) }
      kernel.context.settle()
    }
  }

  /// Tarwin §32: one process creates at most 65,536 live timer objects. The
  /// count is the creator's live objects, not another process's and not the
  /// pool's; destroying one admits exactly one replacement.
  func testTimersCreatedByOneProcessAreLimited() {
    let limit = KernelTimerSpace.maximumPerProcess
    let host = Host(channels: 1, timers: limit + 2, timerShards: 1)
    var first = TimerKernel(host, host.process(handles: limit + 4))
    var second = TimerKernel(host, host.process(handles: 4))
    var names: [UInt64] = []
    names.reserveCapacity(limit)
    for _ in 0..<limit {
      let made = first.calls.call(TarwinCall.timerCreate, [0])
      XCTAssertEqual(made.status, 0)
      names.append(made.first)
    }
    XCTAssertEqual(first.calls.call(TarwinCall.timerCreate, [0]).status, status(32))
    XCTAssertEqual(second.calls.call(TarwinCall.timerCreate, [0]).status, 0)
    first.kernel.close(names[0])
    first.context.settle()
    XCTAssertEqual(first.calls.call(TarwinCall.timerCreate, [0]).status, 0)
  }

  /// `Timer.cancel` and a second `Timer.set` each end the pending arming
  /// with one Cancelled completion.
  func testCancelAndRearmDeliverCancelled() {
    let host = Host(channels: 1)
    host.manualClock.store(1000, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    let timer = kernel.timer()
    XCTAssertFalse(kernel.cancel(timer))
    XCTAssertEqual(kernel.set(timer, at: 5000, port: port, key: 1), 0)
    XCTAssertTrue(kernel.cancel(timer))
    var taken = kernel.take(port)
    XCTAssertEqual(taken.map(\.key), [1])
    XCTAssertNotEqual(taken.first?.error, 0)
    XCTAssertEqual(kernel.set(timer, at: 5000, port: port, key: 2), 0)
    XCTAssertEqual(kernel.set(timer, at: 6000, port: port, key: 3), 0)
    taken = kernel.take(port)
    XCTAssertEqual(taken.map(\.key), [2])
    XCTAssertNotEqual(taken.first?.error, 0)
    host.manualClock.store(6000, ordering: .relaxed)
    kernel.fire()
    XCTAssertEqual(kernel.take(port), [TimerTaken(key: 3, error: 0, count: 1)])
  }

  /// Tarwin §16.5: `Port.cancel` on a timer's key completes the arming as
  /// Cancelled without waiting for its deadline, and the timer arms again.
  func testPortCancelEndsAnArmingBeforeItsDeadline() {
    let host = Host(channels: 1)
    host.manualClock.store(1000, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    let timer = kernel.timer()
    XCTAssertEqual(kernel.set(timer, at: 1 << 40, port: port, key: 7), 0)
    XCTAssertEqual(kernel.kernel.call(TarwinCall.portCancel, [port, 7]).status, 0)
    XCTAssertEqual(host.timers.pointee.pendingCount, 1)
    kernel.context.settle()
    XCTAssertEqual(host.timers.pointee.pendingCount, 0)
    let taken = kernel.take(port)
    XCTAssertEqual(taken.map(\.key), [7])
    XCTAssertNotEqual(taken.first?.error, 0)
    XCTAssertNil(host.timers.pointee.nextDeadline(shard: 0))
    XCTAssertFalse(kernel.cancel(timer))
    XCTAssertEqual(kernel.set(timer, at: 2000, port: port, key: 8), 0)
    host.manualClock.store(2000, ordering: .relaxed)
    kernel.fire()
    XCTAssertEqual(kernel.take(port), [TimerTaken(key: 8, error: 0, count: 1)])
  }

  /// A periodic timer reports how many periods passed since it was last
  /// read, and stops for good once its port is closed.
  func testAPeriodicTimerCountsAndStopsWithItsPort() {
    let host = Host(channels: 1)
    host.manualClock.store(1000, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    let timer = kernel.timer()
    XCTAssertEqual(kernel.setPeriodic(timer, at: 2000, every: 100, port: port, key: 4), 0)
    host.manualClock.store(2000, ordering: .relaxed)
    kernel.fire()
    XCTAssertEqual(kernel.take(port), [TimerTaken(key: 4, error: 0, count: 1)])
    host.manualClock.store(2350, ordering: .relaxed)
    kernel.fire()
    XCTAssertEqual(kernel.take(port), [TimerTaken(key: 4, error: 0, count: 3)])
    XCTAssertNotNil(host.timers.pointee.nextDeadline(shard: 0))
    kernel.kernel.close(port)
    kernel.kernel.ports.settle()
    host.manualClock.store(2400, ordering: .relaxed)
    kernel.fire()
    XCTAssertNil(host.timers.pointee.nextDeadline(shard: 0))
    XCTAssertFalse(kernel.cancel(timer))
  }

  /// Closing a timer's last handle destroys it: its arming completes as
  /// Cancelled, nothing fires later, and the pool gives its slot out again
  /// for as many timers as are ever made.
  func testClosingTheLastHandleDestroysTheTimer() {
    let host = Host(channels: 1, timers: 2)
    host.manualClock.store(1000, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    for round in 0..<40 {
      let timer = kernel.timer()
      let other = kernel.timer()
      XCTAssertEqual(kernel.calls.call(TarwinCall.timerCreate, [0]).status, status(33))
      XCTAssertEqual(kernel.set(timer, at: 1 << 40, port: port, key: UInt64(round)), 0)
      kernel.kernel.close(timer)
      kernel.kernel.close(other)
      kernel.context.settle()
      let taken = kernel.take(port)
      XCTAssertEqual(taken.map(\.key), [UInt64(round)])
      XCTAssertNotEqual(taken.first?.error, 0)
      XCTAssertEqual(host.timers.pointee.timerCount, 0)
      XCTAssertNil(host.timers.pointee.nextDeadline(shard: 0))
    }
    host.manualClock.store(1 << 41, ordering: .relaxed)
    kernel.fire()
    XCTAssertEqual(kernel.take(port), [])
  }

  /// The calls refuse what is not a timer, a timer without the right, and a
  /// destination that is not a port.
  func testNamesAreChecked() {
    let host = Host(channels: 1)
    host.manualClock.store(1000, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    let timer = kernel.timer()
    XCTAssertEqual(kernel.set(0xdead, at: 2000, port: port, key: 1), status(2))
    XCTAssertEqual(kernel.set(port, at: 2000, port: port, key: 1), status(3))
    XCTAssertEqual(kernel.set(timer, at: 2000, port: timer, key: 1), status(3))
    XCTAssertEqual(kernel.calls.call(TarwinCall.timerCancel, [port]).status, status(3))
    XCTAssertEqual(kernel.calls.call(TarwinCall.timerCancel, [0xdead]).status, status(2))
    XCTAssertEqual(kernel.calls.call(TarwinCall.timerCreate, [77]).status, status(1))
    XCTAssertNil(host.timers.pointee.nextDeadline(shard: 0))
  }

  /// Tarwin §17.2 rule 2: only a process with `tessera.power.wake` arms a
  /// wake source, and the earliest Boot wake source is what a system sleep
  /// sets its alarm to.
  func testWakeSourcesNeedTheEntitlement() {
    let host = Host(channels: 1)
    host.manualClock.store(1000, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    let boot = kernel.timer(clock: .boot)
    let steady = kernel.timer()
    XCTAssertEqual(kernel.set(boot, at: 8000, port: port, key: 1, wake: true), status(5))
    XCTAssertNil(host.timers.pointee.nextWakeBoot)
    host.wakeEntitled.store(true, ordering: .relaxed)
    XCTAssertEqual(kernel.set(boot, at: 8000, port: port, key: 1, wake: true), 0)
    XCTAssertEqual(host.timers.pointee.nextWakeBoot, 8000)
    XCTAssertEqual(host.timers.pointee.monotonicWakeSources, 0)
    XCTAssertEqual(kernel.set(steady, at: 9000, port: port, key: 2, wake: true), 0)
    XCTAssertEqual(host.timers.pointee.monotonicWakeSources, 1)
    XCTAssertTrue(kernel.cancel(steady))
    XCTAssertEqual(host.timers.pointee.monotonicWakeSources, 0)
  }

  /// Tarwin §17.1: the Boot clock runs through system sleep, so a Boot timer
  /// whose deadline passed asleep fires on resume while a Monotonic timer
  /// with the same deadline does not.
  func testBootTimersFireAfterASystemSleep() {
    let host = Host(channels: 1)
    host.manualClock.store(1000, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    let boot = kernel.timer(clock: .boot)
    let steady = kernel.timer()
    XCTAssertEqual(kernel.set(boot, at: 8000, port: port, key: 1), 0)
    XCTAssertEqual(kernel.set(steady, at: 8000, port: port, key: 2), 0)
    kernel.fire()
    XCTAssertEqual(kernel.take(port), [])
    host.timers.pointee.systemSlept(for: 50_000)
    kernel.fire()
    XCTAssertEqual(kernel.take(port).map(\.key), [1])
    host.manualClock.store(8000, ordering: .relaxed)
    kernel.fire()
    XCTAssertEqual(kernel.take(port).map(\.key), [2])
  }

  /// Threads on different CPUs create, arm, cancel and close timers while
  /// another fires every shard: each arming ends with exactly one
  /// completion, and nothing is left behind.
  func testConcurrentTimerTrafficCompletesEveryArmingOnce() {
    let threads = 4
    let rounds = 2000
    let host = Host(
      channels: 1, threads: 8, cpus: 8, userWords: 8 * 64, ports: 8, portCapacity: 64, timers: 64,
      timerShards: 4)
    let process = host.process(handles: 256)
    let stop = Atomic<Bool>(false)
    let ticker = Running { () -> Int in
      let mine = TimerKernel(host, process, thread: 7)
      var turns = 0
      while !stop.load(ordering: .relaxed) {
        mine.fire()
        mine.context.settle()
        host.timers.pointee.reclaim()
        turns += 1
      }
      return turns
    }
    let workers = (0..<threads).map { thread in
      Running { () -> Int in
        var mine = TimerKernel(host, process, thread: thread)
        let port = mine.kernel.create()
        var sound = true
        var completed = 0
        for round in 0..<rounds {
          let key = UInt64(round + 1)
          let made = mine.calls.call(TarwinCall.timerCreate, [0])
          guard made.status == 0 else {
            // The pool is waiting for the ticker to return closed timers.
            usleep(50)
            continue
          }
          let timer = made.first
          let now = DispatchTime.now().uptimeNanoseconds
          let deadline = round % 3 == 0 ? now : now + 1 << 40
          sound = sound && mine.set(timer, at: deadline, port: port, key: key) == 0
          switch round % 4 {
          case 0: _ = mine.cancel(timer)
          case 1: _ = mine.kernel.call(TarwinCall.portCancel, [port, key])
          default: break
          }
          mine.kernel.close(timer)
          // Whichever way the arming ended, its one completion arrives.
          var seen: [TimerTaken] = []
          let limit = Date(timeIntervalSinceNow: 20)
          while seen.isEmpty, Date() < limit { seen = mine.take(port) }
          sound = sound && seen.map(\.key) == [key]
          completed += 1
        }
        sound = sound && mine.take(port).isEmpty
        mine.kernel.close(port)
        return sound ? completed : -1
      }
    }
    // A worker that found the pool empty skipped the round; most do not.
    for worker in workers { XCTAssertGreaterThan(worker.result() ?? -1, rounds / 2) }
    waitUntil { host.timers.pointee.timerCount == 0 && host.timers.pointee.pendingCount == 0 }
    stop.store(true, ordering: .relaxed)
    XCTAssertNotNil(ticker.result())
    for shard in 0..<host.timers.pointee.shardCount {
      XCTAssertNil(host.timers.pointee.nextDeadline(shard: shard))
    }
  }
}
