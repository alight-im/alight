import TarwinABI
import TarwinSyscall
import TarwinSyscallEdge
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func blockingEdgeCPUNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func reportBlockingBest(_ name: String, iterations: Int, _ body: () -> Void) {
  var best = UInt64.max
  for _ in 0..<5 {
    let start = blockingEdgeCPUNanoseconds()
    body()
    best = min(best, blockingEdgeCPUNanoseconds() - start)
  }
  print("TarwinSyscallEdgeBenchmarks.\(name): \(Double(best) / Double(iterations)) ns per operation")
}

/// Performance evidence for restart-edge decisions: they are fixed-size word
/// comparisons and never scan waiters, objects or call history.
final class BlockingEdgeBenchmarks: XCTestCase {
  func testDeadlineAndWaitAdmissionBenchmark() {
    let iterations = 500_000
    let user: Range<UInt64> = 0x2000..<0x3000
    var parked = 0
    reportBlockingBest("deadlineAndWaitAdmission", iterations: iterations) {
      for index in 0..<iterations {
        let now = UInt64(index % 128)
        if case .park = admitWaitOnAddress(
          width: index & 1 == 0 ? .bits32 : .bits64,
          address: 0x2000, userRange: user, valueMatches: true,
          deadline: 256, now: now)
        {
          parked += 1
        }
        if admitThreadSleep(deadline: 256, now: now) == .park { parked += 1 }
      }
    }
    XCTAssertGreaterThan(parked, 0)
  }

  func testBlockingRestartDispositionBenchmark() {
    let iterations = 500_000
    var total = 0
    let primitives: [SyscallBlockingPrimitive] = [
      .threadSleep, .waitOnAddress, .portWait, .objectWait,
      .portEnter, .serviceReceive, .virtualCpuRun, .fenceWait,
    ]
    let events: [SyscallExternalEvent] = [
      .freeze, .terminateThread, .terminateProcess, .explicitCancel,
      .deadline, .objectCompletion, .spuriousSchedulerWake,
    ]
    reportBlockingBest("blockingRestartDisposition", iterations: iterations) {
      for index in 0..<iterations {
        if syscallBlockingRestartDisposition(
          primitive: primitives[index % primitives.count],
          event: events[(index / primitives.count) % events.count]) != .notApplicable
        {
          total += 1
        }
      }
    }
    XCTAssertGreaterThan(total, 0)
  }
}
