import XCTest
import TarwinDevice
import TarwinDeviceKit
@testable import TarwinDeviceRestart

private enum RestartCapabilityRecord: Equatable {
  case declareFailure(group: UInt64, lease: GroupLease, failure: DriverFailure)
  case terminate(GroupLease)
  case withdraw(GroupLease)
  case invokeContainment(RestartContainmentToken)
  case replacementScheduled(node: UInt64)
  case abandon(group: UInt64)
  case failed(node: UInt64, group: UInt64)
  case removed(group: UInt64)
  case restored(DriverRestartCompletion)
  case zero(RestartZeroingToken)
  case start(RestartReplacementRequest)
  case arm(DriverRestartTimer)
  case disarm(node: UInt64)
}

private final class RestartCapabilityRecorder: RestartShellCapabilities, @unchecked Sendable {
  private(set) var records: [RestartCapabilityRecord] = []

  func declareKernelFailure(group: UInt64, lease: GroupLease, failure: DriverFailure) {
    records.append(.declareFailure(group: group, lease: lease, failure: failure))
  }

  func terminateProcess(_ lease: GroupLease) { records.append(.terminate(lease)) }
  func withdrawLease(_ lease: GroupLease) { records.append(.withdraw(lease)) }

  func invokeContainment(
    token: RestartContainmentToken, lease: GroupLease, cause: DriverRestartTrigger
  ) { records.append(.invokeContainment(token)) }

  func replacementScheduled(node: UInt64, afterMilliseconds: UInt64) {
    records.append(.replacementScheduled(node: node))
  }

  func abandonKernelRestart(group: UInt64) { records.append(.abandon(group: group)) }

  func markFailed(node: UInt64, group: UInt64) {
    records.append(.failed(node: node, group: group))
  }

  func completeOperationsDeviceRemoved(group: UInt64) {
    records.append(.removed(group: group))
  }

  func serviceRestored(_ completion: DriverRestartCompletion) {
    records.append(.restored(completion))
  }

  func zeroRestartState(token: RestartZeroingToken, memory: MemoryObjectHandle) {
    records.append(.zero(token))
  }

  func startReplacement(_ request: RestartReplacementRequest) {
    records.append(.start(request))
  }

  func armReplacementTimer(_ timer: DriverRestartTimer) { records.append(.arm(timer)) }
  func disarmReplacementTimer(node: UInt64) { records.append(.disarm(node: node)) }
}

final class DriverRestartShellExecutorTests: XCTestCase {
  private func makeExecutor(
    node: UInt64 = 10, group: UInt64 = 70, process: UInt64 = 900
  ) -> (DriverRestartShellExecutor<RestartCapabilityRecorder>, RestartCapabilityRecorder, GroupLease) {
    let capabilities = RestartCapabilityRecorder()
    var executor = DriverRestartShellExecutor(capabilities: capabilities)
    guard case .success = executor.addDevice(node: node, group: group) else {
      fatalError("device addition failed")
    }
    let bound = executor.bindDriver(
      node: node, process: process, epoch: 1, driverVersion: testVersion(),
      restartState: testHandoff(), budgetKind: .storage)
    guard case .success(let lease) = bound else { fatalError("driver binding failed") }
    return (executor, capabilities, lease)
  }

  func testCrashContainmentAndReplacementAreInvokedThroughCapabilities() {
    var (executor, capabilities, lease) = makeExecutor()
    executor.processTerminated(process: lease.process, at: 100)

    XCTAssertEqual(
      capabilities.records.first,
      .declareFailure(group: lease.group, lease: lease, failure: .terminated))
    guard let invocationIndex = capabilities.records.firstIndex(where: {
      if case .invokeContainment = $0 { return true }
      return false
    }), case .invokeContainment(let token) = capabilities.records[invocationIndex]
    else { return XCTFail("expected exact tokened containment invocation") }
    XCTAssertFalse(capabilities.records.contains(.terminate(lease)),
      "an already terminated process must not be killed again")

    // A rejected invocation is only uncertain transport. The executor feeds it
    // back through the sequencer, producing one fresh-token retry rather than
    // treating it as device-containment failure.
    executor.containmentInvocationFinished(token, accepted: false)
    let invocations = capabilities.records.compactMap { record -> RestartContainmentToken? in
      if case .invokeContainment(let token) = record { return token }
      return nil
    }
    XCTAssertEqual(invocations.count, 2)
    XCTAssertNotEqual(invocations[0], invocations[1])
    XCTAssertEqual(invocations[0].group, invocations[1].group)
    XCTAssertEqual(invocations[0].epoch, invocations[1].epoch)

    executor.containmentFinished(group: lease.group, epoch: lease.epoch, at: 110)
    guard let start = capabilities.records.compactMap({ record -> RestartReplacementRequest? in
      if case .start(let request) = record { return request }
      return nil
    }).first else { return XCTFail("expected replacement launch") }
    XCTAssertEqual(start.node, lease.node)
    XCTAssertEqual(start.group, lease.group)
    XCTAssertEqual(start.epochFloor, lease.epoch)
  }

  func testHungProcessWaitsForBothTerminationAndContainment() {
    var (executor, capabilities, lease) = makeExecutor()
    executor.watchdogHung(process: lease.process, at: 1_000)

    XCTAssertTrue(capabilities.records.contains(.terminate(lease)))
    XCTAssertTrue(capabilities.records.contains {
      if case .invokeContainment = $0 { return true }
      return false
    })
    XCTAssertFalse(capabilities.records.contains {
      if case .start = $0 { return true }
      return false
    })

    executor.containmentFinished(group: lease.group, epoch: lease.epoch, at: 1_010)
    XCTAssertFalse(capabilities.records.contains {
      if case .start = $0 { return true }
      return false
    }, "containment alone must not admit a process that may still program the device")

    executor.processTerminationConfirmed(lease: lease, at: 1_020)
    XCTAssertTrue(capabilities.records.contains {
      if case .start = $0 { return true }
      return false
    })
  }

  func testTimerCapabilityIsArmedAtScheduleStepAndCancelledExactly() {
    let capabilities = RestartCapabilityRecorder()
    let executor = DriverRestartShellExecutor(capabilities: capabilities)
    var batch = DriverRestartShellBatch()
    batch.timerUpdate.cancelledNodes = [11]
    batch.timerUpdate.scheduled = [
      DriverRestartTimer(node: 10, deadline: 500, generation: 7)
    ]
    batch.steps = [
      .immediate(.scheduleReplacement(node: 10, afterMilliseconds: 100)),
      .immediate(.markFailed(node: 12, group: 72)),
    ]

    executor.execute(batch)
    XCTAssertEqual(capabilities.records.count, 4)
    XCTAssertEqual(capabilities.records[0], .disarm(node: 11))
    guard case .arm(let timer) = capabilities.records[1] else {
      return XCTFail("timer must be armed when the schedule step is reached")
    }
    XCTAssertEqual(timer.node, 10)
    XCTAssertEqual(capabilities.records[2], .replacementScheduled(node: 10))
    XCTAssertEqual(capabilities.records[3], .failed(node: 12, group: 72))
  }

  func testZeroingAndStartStepsUseTokenedCapabilitiesInOrder() {
    let capabilities = RestartCapabilityRecorder()
    let executor = DriverRestartShellExecutor(capabilities: capabilities)
    let memory = MemoryObjectHandle(rawValue: 77)!
    let zeroToken = RestartZeroingToken(node: 10, memory: memory, generation: 3)
    let request = RestartReplacementRequest(
      node: 10, group: 70, epochFloor: 1,
      restart: RestartInfo(count: 1, lastFailure: "test", state: nil))
    var batch = DriverRestartShellBatch()
    batch.steps = [
      .zeroRestartState(token: zeroToken, memory: memory),
      .startReplacement(request),
    ]

    executor.execute(batch)
    XCTAssertEqual(capabilities.records, [.zero(zeroToken), .start(request)])
  }

  func testRemovalCompletionAndFailureAreForwardedWithoutGuessing() {
    var (executor, capabilities, lease) = makeExecutor()
    executor.watchdogHung(process: lease.process, at: 1)
    executor.deviceRemoved(node: lease.node, at: 2)
    XCTAssertTrue(capabilities.records.contains(.removed(group: lease.group)))
    XCTAssertFalse(capabilities.records.contains {
      if case .start = $0 { return true }
      return false
    })

    var (secondExecutor, secondCapabilities, secondLease) = makeExecutor(node: 20, group: 80)
    secondExecutor.watchdogHung(process: secondLease.process, at: 10)
    secondExecutor.containmentFailed(group: secondLease.group, epoch: secondLease.epoch, at: 11)
    XCTAssertTrue(secondCapabilities.records.contains(.abandon(group: secondLease.group)))
    XCTAssertTrue(
      secondCapabilities.records.contains(.failed(node: secondLease.node, group: secondLease.group)))
  }

  func testSuccessfulReplacementRestorationIsPublishedOnce() {
    var (executor, capabilities, lease) = makeExecutor()
    executor.processTerminated(process: lease.process, at: 100)
    executor.containmentFinished(group: lease.group, epoch: lease.epoch, at: 110)
    let replacement = GroupLease(node: lease.node, group: lease.group, process: 901, epoch: 2)
    guard case .success(let created) = executor.replacementLeaseCreated(
      node: replacement.node, process: replacement.process, epoch: replacement.epoch)
    else { return XCTFail("replacement lease rejected") }
    XCTAssertEqual(created, replacement)

    executor.replacementStartSucceeded(lease: replacement, at: 130)
    let restored = capabilities.records.compactMap { record -> DriverRestartCompletion? in
      if case .restored(let completion) = record { return completion }
      return nil
    }
    XCTAssertEqual(restored.count, 1)
    XCTAssertEqual(restored.first?.node, lease.node)
    XCTAssertEqual(restored.first?.outageMilliseconds, 30)
  }
}
