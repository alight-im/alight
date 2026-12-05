import Foundation
import Synchronization
import TarwinArchX64
import TarwinPower
import TarwinPowerPorts
import XCTest

/// A hosted CPU that decides as `X64HaltIdlePort` does, with a semaphore in
/// place of the interrupt that ends HLT or a processor-control port read.
private final class ModelHaltCPU: IdleEntryPort {
  let wake: X64IdleInterruptWake
  let portReads: X64PortReadIdle?
  var expected: UInt64 = 0
  let interrupt = DispatchSemaphore(value: 0)
  var halts = 0
  var reads: [UInt16] = []

  init(wake: X64IdleInterruptWake, portReads: X64PortReadIdle?) {
    self.wake = wake
    self.portReads = portReads
  }

  func admits(_ entry: IdleEntry) -> Bool {
    x64HaltIdleAdmits(entry, portReads: portReads != nil)
  }

  func enter(_ entry: IdleEntry) -> IdleStay {
    switch entry {
    case .architectural:
      return x64InterruptWait(
        wake: wake, expected: expected, current: { wake.load() },
        wait: {
          halts += 1
          interrupt.wait()
        })
    case .portRead(let port):
      guard portReads != nil, port != 0 else { return .rejected }
      return x64InterruptWait(
        wake: wake, expected: expected, current: { wake.load() },
        wait: {
          reads.append(port)
          interrupt.wait()
        })
    case .monitorWait, .firmwareCall:
      return .rejected
    }
  }
}

final class X64InterruptWakeTests: XCTestCase {
  private func withWake(_ body: (X64IdleInterruptWake) -> Void) {
    let memory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: X64IdleInterruptWake.byteCount, alignment: 8)
    defer { memory.deallocate() }
    guard
      let wake = unsafe X64IdleInterruptWake(
        storage: memory.baseAddress!, bytes: memory.count)
    else { return XCTFail() }
    body(wake)
  }

  func testWakeStorageMustHoldBothWordsAligned() {
    let memory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: X64IdleInterruptWake.byteCount + 8, alignment: 8)
    defer { memory.deallocate() }
    let base = memory.baseAddress!
    XCTAssertNil(
      unsafe X64IdleInterruptWake(storage: base, bytes: X64IdleInterruptWake.byteCount - 1))
    XCTAssertNil(
      unsafe X64IdleInterruptWake(storage: base + 4, bytes: X64IdleInterruptWake.byteCount))
    XCTAssertNotNil(
      unsafe X64IdleInterruptWake(storage: base + 8, bytes: X64IdleInterruptWake.byteCount))
  }

  func testWhatACPUWithoutMonitorWaitAdmits() {
    XCTAssertTrue(x64HaltIdleAdmits(.architectural, portReads: false))
    XCTAssertFalse(x64HaltIdleAdmits(.portRead(0x414), portReads: false))
    XCTAssertTrue(x64HaltIdleAdmits(.portRead(0x414), portReads: true))
    XCTAssertFalse(x64HaltIdleAdmits(.portRead(0), portReads: true))
    XCTAssertFalse(x64HaltIdleAdmits(.monitorWait(0), portReads: true))
    XCTAssertFalse(x64HaltIdleAdmits(.firmwareCall(0), portReads: true))
    // A settle port a table cannot name is not a policy.
    XCTAssertNil(X64PortReadIdle(settlePort: 0))
    XCTAssertNotNil(X64PortReadIdle(settlePort: nil))
    XCTAssertEqual(X64PortReadIdle(settlePort: 0x408)?.settlePort, 0x408)
  }

  func testACPUWithMonitorWaitReadsPortsOnlyWhenTheBoardAllows() {
    let processor = X64MonitorWaitCapabilities(
      cpuid1ECX: 1 << 3, leaf5: (eax: 64, ebx: 64, ecx: 3, edx: 0x0000_2110))
    let without = X64MonitorWaitCapabilities(
      cpuid1ECX: 0, leaf5: (eax: 0, ebx: 0, ecx: 0, edx: 0))
    XCTAssertFalse(x64IdleAdmits(.portRead(0x414), capabilities: processor, portReads: false))
    XCTAssertTrue(x64IdleAdmits(.portRead(0x414), capabilities: processor, portReads: true))
    XCTAssertFalse(x64IdleAdmits(.portRead(0), capabilities: processor, portReads: true))
    XCTAssertTrue(x64IdleAdmits(.monitorWait(0x10), capabilities: processor, portReads: true))
    XCTAssertFalse(x64IdleAdmits(.portRead(0x414), capabilities: without, portReads: true))
  }

  /// A waker is told to send an interrupt exactly while the CPU is in, or
  /// committed to, a wait that only an interrupt ends.
  func testAWakerSendsAnInterruptOnlyToAWaitingCPU() {
    withWake { wake in
      let seen = wake.load()
      XCTAssertFalse(wake.needsInterrupt)
      // Nobody waits: the advance alone is the wake.
      XCTAssertFalse(wake.signal())
      XCTAssertEqual(wake.load(), seen + 1)

      // A wake sent after the idle loop looked ends the pass with no wait.
      var waited = false
      XCTAssertEqual(
        x64InterruptWait(
          wake: wake, expected: seen, current: { wake.load() }, wait: { waited = true }),
        .woken)
      XCTAssertFalse(waited)
      XCTAssertFalse(wake.needsInterrupt)

      // Nothing was sent: the CPU waits, and a waker during the wait must
      // send the interrupt.
      var toldDuringWait = false
      XCTAssertEqual(
        x64InterruptWait(
          wake: wake, expected: seen + 1, current: { wake.load() },
          wait: { toldDuringWait = wake.signal() }),
        .stayed(contextLost: false))
      XCTAssertTrue(toldDuringWait)
      XCTAssertFalse(wake.needsInterrupt)
      XCTAssertEqual(wake.load(), seen + 2)
    }
  }

  /// On a CPU with MONITOR/MWAIT the word wakers advance is the monitored
  /// one; the wake only says whether a store is enough.
  func testAMonitoredWordIsTheSequenceOfAPortReadWait() {
    withWake { wake in
      var monitored: UInt64 = 7
      var waited = false
      monitored += 1
      XCTAssertFalse(wake.needsInterrupt)
      XCTAssertEqual(
        x64InterruptWait(wake: wake, expected: 7, current: { monitored }, wait: { waited = true }),
        .woken)
      XCTAssertFalse(waited)
      XCTAssertEqual(
        x64InterruptWait(
          wake: wake, expected: 8, current: { monitored },
          wait: { waited = wake.needsInterrupt }),
        .stayed(contextLost: false))
      XCTAssertTrue(waited)
    }
  }

  /// The idle entry path over a CPU that decides as the HLT port does: a
  /// port-read state is entered where the board allows it, and withdrawn
  /// at boot where it does not.
  func testEntryPathOverTheHaltDecisions() {
    let states = [
      CPUIdleState.architectural,
      CPUIdleState(
        cState: .portRead(0x414), type: 2, latencyUS: 18, residencyFactor: 3,
        timerAlwaysRuns: true)!,
      CPUIdleState(
        cState: .monitorWait(0x20), type: 3, latencyUS: 350, residencyFactor: 3,
        timerAlwaysRuns: true)!,
    ]
    let ranges = [CPUIdleRange(start: 0, count: 3)!]
    let bookMemory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: IdleResidencyBook.byteCount(cpuCount: 1, widestCount: 3)!, alignment: 8)
    let withdrawalMemory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: IdleStateWithdrawals.byteCount(cpuCount: 1)!, alignment: 8)
    defer {
      bookMemory.deallocate()
      withdrawalMemory.deallocate()
    }
    withWake { wake in
      states.withUnsafeBufferPointer { stateBuffer in
        ranges.withUnsafeBufferPointer { rangeBuffer in
          guard let set = CPUIdleStateSet(states: stateBuffer, ranges: rangeBuffer),
            let book = IdleResidencyBook(initializing: bookMemory, cpuCount: 1, widestCount: 3),
            let withdrawals = IdleStateWithdrawals(initializing: withdrawalMemory, cpuCount: 1)
          else { return XCTFail() }
          let cpu = ModelHaltCPU(wake: wake, portReads: X64PortReadIdle(settlePort: 0x408))
          // The MWAIT state is one this CPU does not have.
          XCTAssertEqual(set.withdrawUnenterable(cpu: 0, port: cpu, withdrawals: withdrawals), 1)
          XCTAssertTrue(withdrawals.isWithdrawn(cpu: 0, state: 2))

          cpu.expected = wake.load()
          cpu.interrupt.signal()
          let deep = set.enterIdle(
            cpu: 0, index: 2, port: cpu, book: book, withdrawals: withdrawals, bootNow: { 0 })
          XCTAssertEqual(deep?.state, 1)
          XCTAssertEqual(deep?.stay, .stayed(contextLost: false))
          XCTAssertEqual(cpu.reads, [0x414])
          XCTAssertEqual(cpu.halts, 0)

          // A wake sent since the loop looked: no wait in any state.
          _ = wake.signal()
          let woken = set.enterIdle(
            cpu: 0, index: 2, port: cpu, book: book, withdrawals: withdrawals, bootNow: { 0 })
          XCTAssertEqual(woken?.stay, .woken)
          XCTAssertEqual(cpu.reads, [0x414])

          // The same table on a board that does not allow port reads.
          withdrawals.reinstate(cpu: 0)
          let plain = ModelHaltCPU(wake: wake, portReads: nil)
          XCTAssertEqual(
            set.withdrawUnenterable(cpu: 0, port: plain, withdrawals: withdrawals), 2)
          plain.expected = wake.load()
          plain.interrupt.signal()
          let halted = set.enterIdle(
            cpu: 0, index: 2, port: plain, book: book, withdrawals: withdrawals, bootNow: { 0 })
          XCTAssertEqual(halted?.state, 0)
          XCTAssertEqual(halted?.stay, .stayed(contextLost: false))
          XCTAssertEqual(plain.halts, 1)
          XCTAssertEqual(plain.reads, [])
        }
      }
    }
  }

  /// An idle loop and a waker on two threads: every item of work handed
  /// over is run, though the CPU halts whenever it finds none, and an
  /// interrupt is sent only for a wait. The waker hands over the next item
  /// the moment the last one ran, which is when the loop is deciding to
  /// wait. A lost wake would leave the CPU halted with work queued, and the
  /// hand-over would not finish.
  func testNoWakeIsLostBetweenAnIdleLoopAndAWaker() {
    let items = 200_000
    withWake { wake in
      let pending = Atomic<Int>(0)
      let ran = Atomic<Int>(0)
      nonisolated(unsafe) var halts = 0
      var interrupts = 0
      let interrupt = DispatchSemaphore(value: 0)
      let finished = DispatchSemaphore(value: 0)
      let idle = Thread {
        while ran.load(ordering: .sequentiallyConsistent) < items {
          let expected = wake.load()
          let found = pending.exchange(0, ordering: .sequentiallyConsistent)
          if found != 0 {
            ran.add(found, ordering: .sequentiallyConsistent)
            continue
          }
          _ = x64InterruptWait(
            wake: wake, expected: expected, current: { wake.load() },
            wait: {
              halts += 1
              interrupt.wait()
            })
        }
        finished.signal()
      }
      idle.start()
      let deadline = Date().addingTimeInterval(120)
      var lost = false
      handOver: for item in 0..<items {
        pending.add(1, ordering: .sequentiallyConsistent)
        if wake.signal() {
          interrupts += 1
          interrupt.signal()
        }
        var spins = 0
        while ran.load(ordering: .sequentiallyConsistent) <= item {
          spins += 1
          if spins % 4_096 == 0 {
            sched_yield()
            if Date() > deadline {
              lost = true
              break handOver
            }
          }
        }
      }
      XCTAssertFalse(lost, "an item was handed over and never run")
      if lost {
        // Let the halted loop end so the test's memory can go.
        ran.store(items, ordering: .sequentiallyConsistent)
        interrupt.signal()
      }
      XCTAssertEqual(finished.wait(timeout: .now() + 60), .success)
      XCTAssertEqual(ran.load(ordering: .sequentiallyConsistent), items)
      // Every completed wait was ended by an interrupt a waker was told to
      // send; a wait that did not happen needed none.
      XCTAssertLessThanOrEqual(halts, interrupts)
      XCTAssertGreaterThan(halts, 0)
      XCTAssertFalse(wake.needsInterrupt)
    }
  }

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  /// A wake and the idle pass it ends touch that CPU's two words only: the
  /// pair costs the same on 16 CPUs and on 4,096.
  func testWakeCostDoesNotGrowWithCPUCount() {
    func measure(_ cpus: Int) -> UInt64 {
      let memory = UnsafeMutableRawBufferPointer.allocate(
        byteCount: X64IdleInterruptWake.byteCount * cpus, alignment: 64)
      defer { memory.deallocate() }
      var wakes: [X64IdleInterruptWake] = []
      for cpu in 0..<cpus {
        guard
          let wake = unsafe X64IdleInterruptWake(
            storage: memory.baseAddress! + cpu * X64IdleInterruptWake.byteCount,
            bytes: X64IdleInterruptWake.byteCount)
        else { return 0 }
        wakes.append(wake)
      }
      var failures = 0
      var best = UInt64.max
      for round in 0..<8 {
        let start = Self.nanoseconds()
        for step in 0..<50_000 {
          let wake = wakes[((round * 50_000 + step) &* 31) % cpus]
          // The idle loop looks, a waker of the running CPU sends nothing,
          // and the pass ends without a wait.
          let looked = wake.load()
          if wake.signal() { failures &+= 1 }
          let stay = x64InterruptWait(
            wake: wake, expected: looked, current: { wake.load() }, wait: { failures &+= 1 })
          if stay != .woken { failures &+= 1 }
        }
        best = min(best, Self.nanoseconds() - start)
      }
      XCTAssertEqual(failures, 0)
      return best
    }
    let small = measure(16)
    let large = measure(4_096)
    XCTAssertNotEqual(small, 0)
    XCTAssertNotEqual(large, 0)
    print("x64 interrupt wake: \(Double(large) / 50_000) ns per wake and pass on 4,096 CPUs")
    print("x64 interrupt wake batch times (ns per 50000): 16 CPUs \(small), 4096 CPUs \(large)")
    XCTAssertLessThanOrEqual(large, small * 3 + 1_000_000)
  }
}
