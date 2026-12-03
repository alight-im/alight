import Foundation
import TarwinSched
@testable import TarwinSchedKernel
import TarwinTime
import XCTest

// The scheduler's operations at the thread limit of a process (section 32:
// 65,536 threads), on four processors. One host thread plays every context:
// a register switch only records which thread the processor is on, and a
// reschedule interrupt is taken by running the processor's interrupt work
// in turn, so what is measured is the scheduler's own work.

struct FlatState {
  var cpu = 0
  var now: UInt64 = 0
  var pending: [Bool] = []
  var records: UnsafeMutablePointer<KernelSchedulerThread>?
  var threadLimit = 0
  var scheduler: KernelScheduler<FlatPlatform>?
  var draining = false
}

enum FlatPlatform: KernelSchedulerPlatform {
  typealias Machine = HostMachine
  // Used by one test at a time, on the thread that runs it.
  nonisolated(unsafe) static var state = FlatState()

  static func counterTicks() -> UInt64 {
    state.now += 50
    return state.now
  }
  static func maskInterrupts() -> UInt64 { 1 }
  static func restoreInterrupts(_ state: UInt64) {}
  static func enableInterrupts() {}
  static func currentCPU() -> Int { state.cpu }
  static func setDeadline(_ monotonic: UInt64?) -> Bool { true }
  static func switchThread(from: UInt64, to: UInt64, on cpu: Int) {}
  static func sendReschedule(to cpu: Int) -> Bool {
    state.pending[cpu] = true
    return true
  }
  static func spinHint() { drain() }
  static func waitForInterrupt() {}
  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? {
    guard thread >= 1, thread <= UInt64(state.threadLimit), let records = state.records else {
      return nil
    }
    return records + Int(thread)
  }
  static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    SchedulerThreadPlacement(
      job: 1, requiredFeatures: 0, demand: 0, jobUsedPpb: 0, jobLimitPpb: 4_000_000_000,
      entitled: true)
  }
  static func fault(_ fault: KernelSchedulerFault) -> Never { fatalError("scheduler fault \(fault)") }

  /// Take every pending reschedule interrupt on its processor.
  static func drain() {
    guard !state.draining, let scheduler = state.scheduler else { return }
    state.draining = true
    let home = state.cpu
    var any = true
    while any {
      any = false
      for cpu in state.pending.indices where state.pending[cpu] {
        state.pending[cpu] = false
        state.cpu = cpu
        scheduler.rescheduleInterrupt()
        scheduler.interruptThreadWork()
        any = true
      }
    }
    state.cpu = home
    state.draining = false
  }
}

final class KernelSchedulerBenchmarks: XCTestCase {
  private let cpus = 4
  private let residents = 65_536
  private var memory: UnsafeMutableRawBufferPointer?
  private var clocks: UnsafeMutablePointer<SystemClocks>?

  /// A scheduler holding `residents` sleeping threads on processor 0.
  private func filled() -> KernelScheduler<FlatPlatform> {
    typealias Scheduler = KernelScheduler<FlatPlatform>
    let records = UnsafeMutablePointer<KernelSchedulerThread>.allocate(capacity: residents + 1)
    records.initialize(repeating: KernelSchedulerThread(), count: residents + 1)
    FlatPlatform.state = FlatState(
      pending: [Bool](repeating: false, count: cpus), records: records, threadLimit: residents)
    let clocks = UnsafeMutablePointer<SystemClocks>.allocate(capacity: 1)
    clocks.initialize(to: SystemClocks(frequency: 1_000_000_000, counter: 0)!)
    let memory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Scheduler.storageBytes(cpus: cpus, threadsPerCPU: residents, timerSlots: residents)!,
      alignment: 64)
    self.memory = memory
    self.clocks = clocks
    let described = [KernelSchedulerCPU](
      repeating: KernelSchedulerCPU(
        cluster: 0, features: .max, capacity: 1_000, energy: 1, efficiency: false,
        isolatedSiblings: false), count: cpus)
    let scheduler = described.withUnsafeBufferPointer { described in
      Scheduler.compose(
        in: memory, cpus: described, clocks: UnsafePointer(clocks), threadsPerCPU: residents,
        timerSlots: residents, now: 0, machine: { _ in HostMachine() })
    }!
    FlatPlatform.state.scheduler = scheduler
    for thread in 1...UInt64(residents) {
      XCTAssertTrue(scheduler.create(thread: thread, qos: SchedClass.normal))
    }
    return scheduler
  }

  override func tearDown() {
    FlatPlatform.state.records?.deallocate()
    FlatPlatform.state = FlatState()
    memory?.deallocate()
    clocks?.deallocate()
    memory = nil
    clocks = nil
  }

  /// Wake a thread onto whichever processor placement gives it, let that
  /// processor take its interrupt, and block the thread again.
  func testWakeAndBlockBenchmarkAtThreadLimit() {
    let scheduler = filled()
    var thread: UInt64 = 1
    measure {
      for _ in 0..<1_024 {
        XCTAssertTrue(scheduler.wake(thread))
        FlatPlatform.drain()
        XCTAssertTrue(scheduler.block(thread))
        thread = thread % UInt64(residents) + 1
      }
    }
  }

  /// Arm a sleep, wake the sleeper early and take its timer back, beside
  /// tens of thousands of armed sleeps.
  func testSleepAndEarlyWakeBenchmarkBesideArmedSleeps() {
    let scheduler = filled()
    // Each of these threads runs, arms a far deadline and sleeps on.
    let sleepers = 32_768
    for thread in 1...UInt64(sleepers) {
      XCTAssertTrue(scheduler.wake(thread))
      FlatPlatform.drain()
      let cpu = scheduler.resident(of: thread)!
      FlatPlatform.state.cpu = cpu
      let mask = scheduler.enter()
      let now = scheduler.time(at: FlatPlatform.counterTicks())
      // Left armed: on one host thread a sleeper would continue at once and
      // take its timer back, so the timer is armed beside the sleep.
      XCTAssertNotNil(
        scheduler.timers(cpu).pointee.arm(
          deadline: now.monotonic + 3_600_000_000_000 + thread, at: now, tolerance: .strict,
          cookie: thread))
      XCTAssertNotNil(scheduler.withRunQueue(cpu) { $0.blockRunning(now: scheduler.monotonic()) }!)
      scheduler.settle(cpu)
      scheduler.leave(mask)
    }
    FlatPlatform.state.cpu = 0
    var thread = UInt64(sleepers) + 1
    measure {
      for _ in 0..<1_024 {
        XCTAssertTrue(scheduler.wake(thread))
        FlatPlatform.drain()
        FlatPlatform.state.cpu = scheduler.resident(of: thread)!
        // On one host thread the sleeper continues at once, as if woken.
        XCTAssertEqual(
          scheduler.sleep(until: scheduler.monotonic() + 1_000_000_000, tolerance: .standard),
          .woken)
        thread += 1
      }
    }
  }

  /// Create and remove a thread beside the thread limit's worth of others.
  func testCreateAndRemoveBenchmarkAtThreadLimit() {
    let scheduler = filled()
    guard case .removed = scheduler.remove(1) else { return XCTFail() }
    measure {
      for _ in 0..<1_024 {
        XCTAssertTrue(scheduler.create(thread: 1, qos: SchedClass.interactive))
        guard case .removed = scheduler.remove(1) else { return XCTFail() }
      }
    }
  }

  /// A processor's interrupt work with nothing due, beside the thread
  /// limit's worth of sleeping threads.
  func testInterruptThreadWorkBenchmarkAtThreadLimit() {
    let scheduler = filled()
    XCTAssertTrue(scheduler.wake(1))
    FlatPlatform.drain()
    measure {
      for _ in 0..<4_096 {
        scheduler.timerInterrupt()
        scheduler.interruptThreadWork()
      }
    }
  }
}
