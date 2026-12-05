import Foundation
import TarwinDevice
import TarwinDeviceKit
import TarwinDeviceRestart
import XCTest

final class RuntimeTests: XCTestCase {
  private func runtime(
    node: UInt64 = 10, group: UInt64 = 70, process: UInt64 = 900,
    members: [UInt64]? = nil
  ) -> (DriverRestartRuntime, GroupLease) {
    var runtime = DriverRestartRuntime()
    for member in members ?? [node] {
      XCTAssertTrue(runtime.addDevice(node: member, group: group).isSuccess)
    }
    let result = runtime.bindDriver(
      node: node, process: process, epoch: 1, driverVersion: testVersion(),
      restartState: testHandoff(), budgetKind: .storage)
    switch result {
    case .success(let lease): return (runtime, lease)
    case .failure(let rejection): fatalError("binding failed: \(rejection)")
    }
  }

  func testTheRuntimeComposesFailureContainmentAndImmediateReplacement() throws {
    var (runtime, lease) = runtime()
    let failure = runtime.processTerminated(process: 900, at: 0)
    XCTAssertTrue(failure.effects.contains(.containDevice(lease, cause: .terminated)))
    XCTAssertTrue(failure.timerUpdate.scheduled.isEmpty)

    let ready = runtime.containmentFinished(group: 70, epoch: 1, at: 10)
    XCTAssertNotNil(startRequest(ready.effects))
    let replacement = try runtime.replacementLeaseCreated(node: 10, process: 901, epoch: 2).get()
    let restored = runtime.replacementStartSucceeded(lease: replacement, at: 200)
    XCTAssertEqual(restored.effects.count, 1)
    XCTAssertEqual(runtime.center.orchestrator(for: 10)?.state, .running)
  }

  private func reachWaitingForBackoff(
    _ runtime: inout DriverRestartRuntime, firstLease: GroupLease
  ) -> GroupLease {
    _ = runtime.processTerminated(process: firstLease.process, at: 0)
    _ = runtime.containmentFinished(group: firstLease.group, epoch: firstLease.epoch, at: 10)
    let replacement = GroupLease(
      node: firstLease.node, group: firstLease.group,
      process: firstLease.process + 1, epoch: firstLease.epoch + 1)
    switch runtime.replacementLeaseCreated(
      node: replacement.node, process: replacement.process, epoch: replacement.epoch)
    {
    case .success(let granted): XCTAssertEqual(granted, replacement)
    case .failure(let rejection): XCTFail("replacement lease rejected: \(rejection)")
    }
    _ = runtime.replacementStartFailed(lease: replacement, processTerminated: true, at: 20)
    _ = runtime.containmentFinished(group: firstLease.group, epoch: replacement.epoch, at: 30)
    return replacement
  }

  func testBackoffIsArmedOnceAndFiresThroughExactRuntimeOwnership() {
    var (runtime, lease) = runtime()
    _ = reachWaitingForBackoff(&runtime, firstLease: lease)
    guard let timer = runtime.timers.timer(for: 10) else {
      return XCTFail("the backoff effect did not arm a replacement timer")
    }

    XCTAssertTrue(runtime.tick(at: timer.deadline - 1).effects.isEmpty)
    XCTAssertEqual(runtime.timers.timer(for: 10), timer)
    let fired = runtime.tick(at: timer.deadline)
    XCTAssertEqual(fired.firedTimers, [timer])
    guard let request = startRequest(fired.effects) else {
      return XCTFail("the exact timer did not start the replacement")
    }
    XCTAssertEqual(request.node, 10)
    XCTAssertNil(runtime.timers.timer(for: 10))
  }

  func testATimerSourceDeliveryMustBeTheLiveTokenAndIsConsumedExactlyOnce() {
    var (runtime, lease) = runtime()
    _ = reachWaitingForBackoff(&runtime, firstLease: lease)
    guard let timer = runtime.timers.timer(for: 10) else {
      return XCTFail("the backoff effect did not arm a replacement timer")
    }
    let stale = DriverRestartTimer(
      node: timer.node, deadline: timer.deadline, generation: timer.generation + 100)
    XCTAssertTrue(runtime.timerDelivered(stale, at: timer.deadline).isEmpty)
    XCTAssertEqual(runtime.timers.timer(for: 10), timer)
    XCTAssertTrue(runtime.timerDelivered(timer, at: timer.deadline - 1).isEmpty)
    XCTAssertEqual(runtime.timers.timer(for: 10), timer)

    let delivered = runtime.timerDelivered(timer, at: timer.deadline)
    XCTAssertEqual(delivered.firedTimers, [timer])
    XCTAssertNotNil(startRequest(delivered.effects))
    XCTAssertTrue(runtime.timerDelivered(timer, at: timer.deadline).isEmpty)
  }

  func testRemovalOfAnotherGroupMemberCancelsTheBoundNodesPendingTimer() {
    var (runtime, lease) = runtime(members: [10, 11])
    _ = reachWaitingForBackoff(&runtime, firstLease: lease)
    XCTAssertNotNil(runtime.timers.timer(for: 10))

    let removed = runtime.deviceMemberRemoved(node: 11, at: 200)
    XCTAssertTrue(removed.effects.contains(.completeOperationsDeviceRemoved(group: 70)))
    XCTAssertEqual(removed.timerUpdate.cancelledNodes, [10])
    XCTAssertNil(runtime.timers.timer(for: 10))
    XCTAssertEqual(runtime.center.bindingCount, 0)
  }

  func testRemovalOfTheBoundNodeCancelsItsPendingTimer() {
    var (runtime, lease) = runtime()
    _ = reachWaitingForBackoff(&runtime, firstLease: lease)
    XCTAssertNotNil(runtime.timers.timer(for: 10))

    let removed = runtime.deviceRemoved(node: 10, at: 200)
    XCTAssertTrue(removed.effects.contains(.completeOperationsDeviceRemoved(group: 70)))
    XCTAssertEqual(removed.timerUpdate.cancelledNodes, [10])
    XCTAssertTrue(runtime.timers.isEmpty)
  }

  func testBoundedTickLeavesUndeliveredDueWorkForTheNextManagerTick() throws {
    var runtime = DriverRestartRuntime()
    var leases: [GroupLease] = []
    for index in 0..<2 {
      let node = UInt64(10 + index)
      let group = UInt64(70 + index)
      let process = UInt64(900 + index)
      XCTAssertTrue(runtime.addDevice(node: node, group: group).isSuccess)
      let lease = try runtime.bindDriver(
        node: node, process: process, epoch: 1, driverVersion: testVersion(),
        restartState: testHandoff(), budgetKind: .storage).get()
      leases.append(lease)
      _ = runtime.processTerminated(process: process, at: 0)
      _ = runtime.containmentFinished(group: group, epoch: 1, at: 10)
      let replacement = try runtime.replacementLeaseCreated(
        node: node, process: process + 100, epoch: 2).get()
      _ = runtime.replacementStartFailed(lease: replacement, processTerminated: true, at: 20)
      _ = runtime.containmentFinished(group: group, epoch: 2, at: 30)
      XCTAssertNotNil(runtime.timers.timer(for: node))
    }

    let firstTick = runtime.tick(at: 120, limit: 1)
    XCTAssertEqual(firstTick.firedTimers.count, 1)
    XCTAssertEqual(startRequest(firstTick.effects)?.node, firstTick.firedTimers[0].node)
    let secondTick = runtime.tick(at: 120, limit: 1)
    XCTAssertEqual(secondTick.firedTimers.count, 1)
    XCTAssertNotEqual(firstTick.firedTimers[0].node, secondTick.firedTimers[0].node)
    XCTAssertTrue(runtime.timers.isEmpty)
    XCTAssertEqual(leases.count, 2)
  }
}

final class RuntimeBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measureIdleTick(population: Int) -> Double {
    var timers = DriverRestartTimerQueue()
    for node in 1...population {
      XCTAssertNotNil(
        timers.schedule(
          node: UInt64(node), afterMilliseconds: 10_000, now: 0))
    }
    var runtime = DriverRestartRuntime(timers: timers)
    let rounds = 1_000
    let batches = 12
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for round in 0..<rounds {
        XCTAssertTrue(runtime.tick(at: UInt64(round)).isEmpty)
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return Double(best) / Double(rounds)
  }

  func testIdleTickCostDoesNotGrowWithUnrelatedPendingRestarts() {
    _ = measureIdleTick(population: 16)
    let small = measureIdleTick(population: 16)
    let large = measureIdleTick(population: 8_192)
    print("DriverRestartRuntime idle tick: \(small) ns beside 16, \(large) ns beside 8192")
    XCTAssertLessThan(large, small * 4)
  }
}

private extension Result {
  var isSuccess: Bool {
    if case .success = self { return true }
    return false
  }
}
