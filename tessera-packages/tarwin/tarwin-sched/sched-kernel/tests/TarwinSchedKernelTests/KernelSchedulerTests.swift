import Foundation
import Synchronization
import TarwinSched
import TarwinSchedKernel
import TarwinTime
import XCTest

final class KernelSchedulerTests: XCTestCase {
  private let millisecond: UInt64 = 1_000_000

  /// Section 12.8: runnable threads end up one to a processor while there
  /// are processors without one.
  func testRunnableThreadsSpreadOverTheProcessors() {
    let world = HostWorld(cpus: 4)
    let stop = Atomic<Bool>(false)
    let spread = Atomic<Bool>(false)
    world.boot { world in
      for thread in 2...4 as ClosedRange<UInt64> {
        world.spawn(thread, qos: SchedClass.normal) { world in
          _ = world.spin { stop.load(ordering: .relaxed) }
        }
      }
      let found = world.spin {
        Set((1...4).map { world.scheduler.resident(of: $0)! }).count == 4
      }
      spread.store(found, ordering: .relaxed)
      stop.store(true, ordering: .relaxed)
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertTrue(spread.load(ordering: .relaxed))
  }

  /// Section 17.2: a sleep ends at its deadline, never before it, with a
  /// stated tolerance and with the class's.
  func testSleepEndsAtItsDeadlineAndNotBefore() {
    let world = HostWorld(cpus: 2)
    let ends = Mutex<[(KernelSleepEnd, Bool)]>([])
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      var deadline = scheduler.monotonic() + 20 * millisecond
      var end = scheduler.sleep(until: deadline, tolerance: .strict)
      ends.withLock { $0.append((end, scheduler.monotonic() >= deadline)) }
      deadline = scheduler.monotonic() + 20 * millisecond
      end = scheduler.sleep(until: deadline)
      ends.withLock { $0.append((end, scheduler.monotonic() >= deadline)) }
      // A deadline already past is no sleep at all.
      end = scheduler.sleep(until: scheduler.monotonic(), tolerance: .strict)
      ends.withLock { $0.append((end, true)) }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let seen = ends.withLock { $0 }
    XCTAssertEqual(seen.count, 3)
    for (end, notEarly) in seen {
      XCTAssertEqual(end, .deadline)
      XCTAssertTrue(notEarly)
    }
  }

  /// A thread woken before its deadline takes its timer back: the timer
  /// does not end a later sleep early.
  func testEarlyWakeCancelsTheSleepTimer() {
    let world = HostWorld(cpus: 2)
    let result = Mutex<(first: KernelSleepEnd?, second: KernelSleepEnd?, notEarly: Bool)>(
      (nil, nil, false))
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      world.spawn(2, qos: SchedClass.normal) { world in
        let first = scheduler.sleep(
          until: scheduler.monotonic() + 60 * millisecond, tolerance: .strict)
        // Past the first deadline: its timer would end this one early.
        let deadline = scheduler.monotonic() + 150 * millisecond
        let second = scheduler.sleep(until: deadline, tolerance: .strict)
        result.withLock { $0 = (first, second, scheduler.monotonic() >= deadline) }
        world.done.signal()
      }
      // Thread 2 is asleep once a wake finds it waiting.
      _ = world.spin { scheduler.wake(2) }
      scheduler.park()
    }
    XCTAssertTrue(world.finish())
    let seen = result.withLock { $0 }
    XCTAssertEqual(seen.first, .woken)
    XCTAssertEqual(seen.second, .deadline)
    XCTAssertTrue(seen.notEarly)
  }

  /// Sections 12.7 rule 2 and 17.2 rule 3: with every thread asleep no
  /// processor takes a timer interrupt until the one that ends the sleep.
  func testNoTimerInterruptWhileNothingIsDue() {
    let world = HostWorld(cpus: 4)
    let interrupts = Atomic<UInt64>(.max)
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      let before = world.timerInterrupts
      _ = scheduler.sleep(until: scheduler.monotonic() + 300 * millisecond, tolerance: .strict)
      interrupts.store(world.timerInterrupts - before, ordering: .relaxed)
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertEqual(interrupts.load(ordering: .relaxed), 1)
  }

  /// Section 12.3: a cluster admits deadline reservations up to what it can
  /// honor, refuses the next, and admits again once one is removed.
  func testDeadlineAdmissionIsBoundedAndReleasedOnRemoval() {
    let world = HostWorld(cpus: 2)
    let result = Mutex<(admitted: Int, refusedAgain: Bool, afterRemoval: Bool)>((0, false, false))
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      func admit(_ thread: UInt64) -> Bool {
        if case .admitted = scheduler.createDeadline(
          thread: thread, budget: 3 * millisecond, period: 10 * millisecond,
          deadline: 10 * millisecond)
        {
          return true
        }
        return false
      }
      var thread: UInt64 = 2
      while thread < 40, admit(thread) { thread += 1 }
      let admitted = Int(thread) - 2
      let refusedAgain = !admit(thread)
      var afterRemoval = false
      if admitted > 0, case .removed = scheduler.remove(2) { afterRemoval = admit(thread) }
      result.withLock { $0 = (admitted, refusedAgain, afterRemoval) }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let seen = result.withLock { $0 }
    XCTAssertGreaterThan(seen.admitted, 0)
    XCTAssertLessThan(seen.admitted, 38)
    XCTAssertTrue(seen.refusedAgain)
    XCTAssertTrue(seen.afterRemoval)
  }

  /// A blocked thread is off its processor when `block` returns and gets no
  /// processor time until it is woken.
  func testBlockedThreadDoesNotRunUntilWoken() {
    let world = HostWorld(cpus: 4)
    let stop = Atomic<Bool>(false)
    let work = Atomic<UInt64>(0)
    let result = Mutex<[Bool]>([])
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      world.spawn(2, qos: SchedClass.normal) { world in
        _ = world.spin {
          work.add(1, ordering: .relaxed)
          return stop.load(ordering: .relaxed)
        }
      }
      var checks = [world.spin { work.load(ordering: .relaxed) > 0 }]
      checks.append(scheduler.block(2))
      let workThen = work.load(ordering: .relaxed)
      let serviceThen = scheduler.serviceTime(2)
      _ = scheduler.sleep(until: scheduler.monotonic() + 30 * millisecond, tolerance: .strict)
      checks.append(work.load(ordering: .relaxed) == workThen)
      checks.append(serviceThen != nil && scheduler.serviceTime(2) == serviceThen)
      checks.append(scheduler.wake(2))
      checks.append(world.spin { work.load(ordering: .relaxed) > workThen })
      stop.store(true, ordering: .relaxed)
      result.withLock { $0 = checks }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertEqual(result.withLock { $0 }, [true, true, true, true, true, true])
  }

  /// A processor taken out of placement gets no woken thread.
  func testOfflineProcessorReceivesNoWokenThread() {
    let world = HostWorld(cpus: 4)
    let stop = Atomic<Bool>(false)
    let running = Atomic<Int>(0)
    let result = Mutex<[Int]>([])
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      precondition(scheduler.setOnline(2, false) && scheduler.setOnline(3, false))
      for thread in 2...7 as ClosedRange<UInt64> {
        world.spawn(thread, qos: SchedClass.normal) { world in
          running.add(1, ordering: .relaxed)
          _ = world.spin { stop.load(ordering: .relaxed) }
        }
      }
      _ = world.spin { running.load(ordering: .relaxed) == 6 }
      _ = scheduler.sleep(until: scheduler.monotonic() + 30 * millisecond, tolerance: .strict)
      let residents = (2...7).map { scheduler.resident(of: $0)! }
      stop.store(true, ordering: .relaxed)
      result.withLock { $0 = residents }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let residents = result.withLock { $0 }
    XCTAssertEqual(residents.count, 6)
    XCTAssertTrue(residents.allSatisfy { $0 == 0 || $0 == 1 }, "\(residents)")
  }

  /// A removed thread is gone from the scheduler: it cannot be woken and
  /// has no service time.
  func testRemovedThreadIsGone() {
    let world = HostWorld(cpus: 2)
    let result = Mutex<[Bool]>([])
    world.boot { world in
      let scheduler = world.scheduler!
      var checks = [scheduler.create(thread: 2, qos: SchedClass.background)]
      checks.append(scheduler.serviceTime(2) != nil)
      if case .removed = scheduler.remove(2) { checks.append(true) } else { checks.append(false) }
      checks.append(!scheduler.wake(2))
      checks.append(scheduler.serviceTime(2) == nil)
      // A thread with no record is refused, not created.
      checks.append(!scheduler.create(thread: UInt64(world.threadLimit) + 1, qos: SchedClass.normal))
      result.withLock { $0 = checks }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertEqual(result.withLock { $0 }, [true, true, true, true, true, true])
  }

  /// Threads that park and wake each other across processors all complete:
  /// no wake is lost and no thread runs on two processors.
  func testParkAndWakeAcrossProcessorsLoseNothing() {
    let world = HostWorld(cpus: 4)
    let rounds = 400
    let parked = Atomic<Int>(0)
    let inside = Atomic<Int>(0)
    let overlapped = Atomic<Bool>(false)
    let finished = Atomic<Int>(0)
    world.boot { world in
      let scheduler = world.scheduler!
      for thread in 2...5 as ClosedRange<UInt64> {
        world.spawn(thread, qos: SchedClass.normal) { world in
          for _ in 0..<rounds {
            scheduler.park()
            parked.add(1, ordering: .relaxed)
          }
          finished.add(1, ordering: .relaxed)
        }
      }
      var next: UInt64 = 2
      let all = world.spin(seconds: 50) {
        // Only one context is ever inside thread 1.
        if inside.add(1, ordering: .relaxed).newValue != 1 {
          overlapped.store(true, ordering: .relaxed)
        }
        scheduler.wake(next)
        next = next == 5 ? 2 : next + 1
        inside.subtract(1, ordering: .relaxed)
        return finished.load(ordering: .relaxed) == 4
      }
      precondition(all)
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertEqual(parked.load(ordering: .relaxed), 4 * rounds)
    XCTAssertFalse(overlapped.load(ordering: .relaxed))
  }

  /// Storage is refused for counts the scheduler does not take, and a
  /// composition in too little memory is refused whole.
  func testCompositionRefusesWhatItCannotHold() {
    typealias Scheduler = KernelScheduler<HostPlatform>
    XCTAssertNil(Scheduler.storageBytes(cpus: 0, threadsPerCPU: 64, timerSlots: 16))
    XCTAssertNil(Scheduler.storageBytes(cpus: 2, threadsPerCPU: 0, timerSlots: 16))
    XCTAssertNil(Scheduler.storageBytes(cpus: 2, threadsPerCPU: 64, timerSlots: 0))
    let small = Scheduler.storageBytes(cpus: 2, threadsPerCPU: 64, timerSlots: 16)!
    let large = Scheduler.storageBytes(cpus: 2, threadsPerCPU: 4_096, timerSlots: 16)!
    XCTAssertGreaterThan(large, small)
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: small - 1, alignment: 64)
    defer { memory.deallocate() }
    var clocks = SystemClocks(frequency: 1_000_000_000, counter: 0)!
    let cpus = [KernelSchedulerCPU](
      repeating: KernelSchedulerCPU(
        cluster: 0, features: .max, capacity: 1_000, energy: 1, efficiency: false,
        isolatedSiblings: false), count: 2)
    let composed = cpus.withUnsafeBufferPointer { cpus in
      Scheduler.compose(
        in: memory, cpus: cpus, clocks: &clocks, threadsPerCPU: 64, timerSlots: 16, now: 0,
        machine: { _ in HostMachine() })
    }
    XCTAssertNil(composed)
  }
}
