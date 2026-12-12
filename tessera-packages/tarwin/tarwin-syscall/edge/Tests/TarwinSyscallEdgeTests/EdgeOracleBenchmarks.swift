import TarwinABI
import TarwinSyscall
import TarwinSyscallEdge
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func oracleCPUNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func reportOracleBest(_ name: String, iterations: Int, _ body: () -> Void) {
  var best = UInt64.max
  for _ in 0..<5 {
    let start = oracleCPUNanoseconds()
    body()
    best = min(best, oracleCPUNanoseconds() - start)
  }
  print("TarwinSyscallEdgeBenchmarks.\(name): \(Double(best) / Double(iterations)) ns per operation")
}

/// Scale evidence for the added conformance oracles: each is fixed-size word
/// comparison or one state transition. None scans processes, threads, waiters
/// or call history.
final class EdgeOracleBenchmarks: XCTestCase {
  func testRegisterConformanceBenchmark() {
    let iterations = 200_000
    let before = [UInt64](repeating: 0x70, count: 31)
    var after = before
    after[0] = 1
    after[1] = 2
    after[2] = 3
    after[3] = 4
    let result = CallResult(status: 1, detail: 2, first: 3, second: 4)
    var clean = 0
    reportOracleBest("arm64RegisterConformance", iterations: iterations) {
      for _ in 0..<iterations {
        if arm64RegisterConformanceIssue(before: before, after: after, result: result) == nil {
          clean += 1
        }
      }
    }
    XCTAssertEqual(clean, iterations * 5)
  }

  func testRestartDecisionBenchmark() {
    let iterations = 500_000
    var parked = 0
    reportOracleBest("restartableEventDecision", iterations: iterations) {
      for index in 0..<iterations {
        let effect = restartableBlockingEventEffect(
          primitive: index & 1 == 0 ? .objectWait : .threadSleep,
          event: index & 2 == 0 ? .spuriousSchedulerWake : .deadline,
          parkEnd: .pending, conditionSatisfied: index & 4 == 0,
          deadline: 1_000, now: UInt64(index % 512))
        if effect == .remainParked { parked += 1 }
      }
    }
    XCTAssertGreaterThan(parked, 0)
  }

  func testProcessThreadEdgeBenchmark() {
    let iterations = 500_000
    var live = 0
    var oracle = ProcessTerminationOracle()
    reportOracleBest("processThreadEdges", iterations: iterations) {
      for index in 0..<iterations {
        if case .threadCount(let count) = applyProcessThreadCount(
          index & 1, event: index & 2 == 0 ? .created : .exited)
        {
          live += count
        }
        _ = oracle.claim(index & 1 == 0 ? .jetsam : .manageKill)
        if index % 1024 == 1023 { oracle = ProcessTerminationOracle() }
      }
    }
    XCTAssertGreaterThan(live, 0)
  }
}

extension EdgeOracleBenchmarks {
  func testLaunchJobEdgeBenchmark() {
    let iterations = 300_000
    var accepted = 0
    var optionsRecord = [UInt8](repeating: 0, count: 64)
    optionsRecord[1] = 0x10
    optionsRecord[8] = 1
    optionsRecord[16] = 1
    var policyRecord = [UInt8](repeating: 0, count: 64)
    policyRecord[0] = 1
    reportOracleBest("launchJobWireValidation", iterations: iterations) {
      for index in 0..<iterations {
        optionsRecord.withUnsafeBytes { raw in
          if let options = LaunchOptionsFacts(wire: raw),
            assessLaunchOptions(options, userRange: 0x1000..<0x8000) == .valid
          {
            accepted += 1
          }
        }
        policyRecord.withUnsafeBytes { raw in
          if let policy = JobPolicyFacts(wire: raw), assessJobPolicy(policy) == .valid {
            accepted += 1
          }
        }
        _ = parentMaySupplyStartupTag(UInt32(index % 8192))
      }
    }
    XCTAssertEqual(accepted, iterations * 10)
  }

  func testVectorStateEdgeBenchmark() {
    let iterations = 300_000
    let before = (0..<128).map { UInt8(truncatingIfNeeded: $0 &* 41 &+ 7) }
    var clean = 0
    reportOracleBest("vectorStateEdges", iterations: iterations) {
      for index in 0..<iterations {
        let frameClean = before.withUnsafeBytes { old in
          before.withUnsafeBytes { new in
            vectorFramePreservationIssue(before: old, after: new) == nil
          }
        }
        var state = ThreadExtendedVectorState()
        let unit = ExtendedVectorUnit.allCases[index % ExtendedVectorUnit.allCases.count]
        _ = state.use(unit)
        let plan = ThreadVectorSwitchPlan(threadState: state)
        if frameClean && vectorSwitchPlanIssue(expectedThreadState: state, produced: plan) == nil {
          clean += 1
        }
      }
    }
    XCTAssertEqual(clean, iterations * 5)
  }

  func testThreadControlBlockEdgeBenchmark() {
    let iterations = 300_000
    var bytes = [UInt8](repeating: 0, count: 64)
    bytes[0] = 0x00
    bytes[1] = 0x14
    var clean = 0
    reportOracleBest("threadControlBlockEdges", iterations: iterations) {
      for index in 0..<iterations {
        let address: UInt64 = index & 1 == 0 ? 0x1400 : 0x1480
        bytes[0] = UInt8(truncatingIfNeeded: address)
        let facts = bytes.withUnsafeBytes { ThreadControlBlockFacts(wire: $0) }
        let addressAssessment = assessThreadControlBlockAddress(
          address: address, userRange: 0x1000..<0x2000, readable: true, writable: true,
          stack: 0x1800..<0x1c00, guardRegion: 0x1000..<0x1400)
        let contentValid = facts.map {
          assessThreadControlBlockContents($0, address: address) == .valid
        } ?? false
        if addressAssessment == .valid && contentValid &&
          threadPointerSwitchIssue(
            destinationTCB: address, sourceTCB: 0x1000, publishedAfterSwitch: address) == nil
        {
          clean += 1
        }
      }
    }
    XCTAssertEqual(clean, iterations * 5)
  }
}

extension EdgeOracleBenchmarks {
  func testSynchronizationTimerWireBenchmark() {
    let iterations = 500_000
    var accepted = 0
    let range: Range<UInt64> = 0x1000..<0x9000
    reportOracleBest("synchronizationTimerWireValidation", iterations: iterations) {
      for index in 0..<iterations {
        let word = UInt64(0x2000 + (index & 0xff) * 8)
        if case .valid = assessSyncWaitWire(
          width: index & 1 == 0 ? .bits32 : .bits64,
          address: word, expected: UInt64(index), deadline: UInt64(index &* 3),
          userRange: range)
        {
          accepted += 1
        }
        if case .valid = assessSyncRequeueWire(
          sourceAddress: word, wakeCountWord: UInt64(index & 3),
          targetAddress: word + 0x1000, moveCountWord: UInt64(index & 1),
          userRange: range)
        {
          accepted += 1
        }
        if case .validPeriodic = assessTimerSetPeriodicWire(
          period: UInt64(index + 1), optionsWord: UInt64(index & 1))
        {
          accepted += 1
        }
        if assessRandomFillWire(outputAddress: word, userRange: range) == .valid {
          accepted += 1
        }
      }
    }
    XCTAssertEqual(accepted, iterations * 20)
  }
}
