import Foundation
import TarwinDevice
import TarwinDeviceKit
import TarwinDeviceRestart
import XCTest

/// Restart manager operations are indexed events, not scans: a lease check,
/// process failure or replacement admission must cost the same beside a small
/// machine and beside a machine with many unrelated devices (Tarwin's
/// performance rule and §19.6 budgets).
final class RestartBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measureIsolation(population: Int) -> Double {
    var table = IsolationLeaseTable()
    for node in 1...population {
      guard table.addDevice(node: UInt64(node), group: UInt64(node + 10_000)).isSuccess else {
        XCTFail("population setup failed")
        return .infinity
      }
    }
    let target: UInt64 = 7
    var epoch: UInt64 = 1
    let rounds = 1_000
    let batches = 20
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard let lease = try? table.grant(node: target, process: 99, epoch: epoch).get(),
          table.status(of: lease) == .current,
          table.revoke(lease)
        else {
          XCTFail("lease lifecycle failed")
          return .infinity
        }
        epoch += 1
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return Double(best) / Double(rounds)
  }

  func testLeaseLifecycleCostDoesNotGrowWithUnrelatedDevices() {
    _ = measureIsolation(population: 16)
    let small = measureIsolation(population: 16)
    let large = measureIsolation(population: 100_000)
    print("IsolationLeaseTable grant+status+revoke: \(small) ns beside 16, \(large) ns beside 100000")
    XCTAssertLessThan(large, small * 4)
  }

  private func measureState(payloadBytes: Int) -> Double {
    let backing = RestartStateTestBacking(byteCount: RestartStateLimits.maximumBytes)
    guard var store = RestartStateStore(backing: backing) else {
      XCTFail("maximum state region was refused")
      return .infinity
    }
    XCTAssertTrue(store.initialize())
    let payload = Array(repeating: UInt8(0x63), count: payloadBytes)
    let rounds = payloadBytes < 16_384 ? 200 : 20
    let batches = 12
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard (try? store.commit(payload: payload, driverFormat: 1).get()) != nil else {
          XCTFail("state commit failed")
          return .infinity
        }
        guard case .snapshot(let snapshot) = store.load(), snapshot.bytes.count == payloadBytes
        else {
          XCTFail("state load failed")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return Double(best) / Double(rounds) / Double(max(payloadBytes, 1))
  }

  func testRestartStateCommitAndLoadAreLinearInPayloadSize() {
    _ = measureState(payloadBytes: 4096)
    let small = measureState(payloadBytes: 4096)
    let large = measureState(payloadBytes: 256 * 1024)
    print("RestartStateStore commit+load: \(small) ns/byte at 4KiB, \(large) ns/byte at 256KiB")
    XCTAssertLessThan(large, small * 4)
  }

  private func measureProcessEvent(population: Int) -> Double {
    var table = DriverRestartOrchestratorTable()
    for index in 0..<population {
      let node = UInt64(index + 1)
      guard table.insert(
        testOrchestrator(
          node: node, group: UInt64(index + 20_000), process: UInt64(index + 50_000), epoch: 1))
      else {
        XCTFail("orchestrator population setup failed")
        return .infinity
      }
    }
    let targetProcess: UInt64 = 50_000 + UInt64(population / 2)
    let targetNode: UInt64 = UInt64(population / 2 + 1)
    let rounds = 200
    let batches = 12
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for round in 0..<rounds {
        let effects = table.watchdogHung(process: targetProcess, at: UInt64(round))
        if effects.isEmpty {
          _ = table.remove(node: targetNode)
          _ = table.insert(
            testOrchestrator(
              node: targetNode, group: UInt64(population / 2 + 20_000),
              process: targetProcess, epoch: UInt64(round + 2)))
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return Double(best) / Double(rounds)
  }

  func testProcessFailureLookupCostDoesNotGrowWithUnrelatedOrchestrators() {
    _ = measureProcessEvent(population: 16)
    let small = measureProcessEvent(population: 16)
    let large = measureProcessEvent(population: 8_192)
    print("DriverRestartOrchestratorTable process event: \(small) ns beside 16, \(large) ns beside 8192")
    XCTAssertLessThan(large, small * 4)
  }

  private func measureShellBatch(stepCount: Int) -> Double {
    let capabilities = RestartShellBenchmarkCapabilities()
    let executor = DriverRestartShellExecutor(capabilities: capabilities)
    var batch = DriverRestartShellBatch()
    batch.timerUpdate.scheduled.reserveCapacity(stepCount)
    batch.steps.reserveCapacity(stepCount)
    for index in 0..<stepCount {
      let node = UInt64(index + 1)
      batch.timerUpdate.scheduled.append(
        DriverRestartTimer(node: node, deadline: 1_000, generation: node))
      batch.steps.append(.immediate(.scheduleReplacement(node: node, afterMilliseconds: 10)))
    }
    // Keep the total number of executed steps similar across populations, so
    // the comparison is cost per step rather than machine noise dominated by
    // batch construction or test harness scaling.
    let rounds = max(1, 16_384 / stepCount)
    let batches = 12
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for _ in 0..<rounds { executor.execute(batch) }
      best = min(best, Self.nanoseconds() - start)
    }
    return Double(best) / Double(rounds) / Double(stepCount)
  }

  func testShellBatchExecutionIsLinearInFanOut() {
    _ = measureShellBatch(stepCount: 64)
    let small = measureShellBatch(stepCount: 64)
    let large = measureShellBatch(stepCount: 8_192)
    print("DriverRestartShellExecutor batch step: \(small) ns at 64, \(large) ns at 8192")
    XCTAssertLessThan(large, small * 4)
  }
}

private final class RestartShellBenchmarkCapabilities: RestartShellCapabilities, @unchecked Sendable {
  func declareKernelFailure(group: UInt64, lease: GroupLease, failure: DriverFailure) {}
  func terminateProcess(_ lease: GroupLease) {}
  func withdrawLease(_ lease: GroupLease) {}
  func invokeContainment(
    token: RestartContainmentToken, lease: GroupLease, cause: DriverRestartTrigger
  ) {}
  func replacementScheduled(node: UInt64, afterMilliseconds: UInt64) {}
  func abandonKernelRestart(group: UInt64) {}
  func markFailed(node: UInt64, group: UInt64) {}
  func completeOperationsDeviceRemoved(group: UInt64) {}
  func serviceRestored(_ completion: DriverRestartCompletion) {}
  func zeroRestartState(token: RestartZeroingToken, memory: MemoryObjectHandle) {}
  func startReplacement(_ request: RestartReplacementRequest) {}
  func armReplacementTimer(_ timer: DriverRestartTimer) {}
  func disarmReplacementTimer(node: UInt64) {}
}

private extension Result {
  var isSuccess: Bool {
    if case .success = self { return true }
    return false
  }
}
