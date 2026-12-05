import XCTest
import TarwinDevice
import TarwinDeviceKit
@testable import TarwinDeviceRestart

final class RestartEffectSequencerTests: XCTestCase {
  private func request(
    node: UInt64 = 10, group: UInt64 = 70, epochFloor: UInt64 = 1
  ) -> RestartReplacementRequest {
    RestartReplacementRequest(
      node: node, group: group, epochFloor: epochFloor,
      restart: RestartInfo(count: 1, lastFailure: "test", state: nil))
  }

  private func zero(_ raw: UInt64 = 77) -> DriverRestartEffect {
    .zeroRestartState(MemoryObjectHandle(rawValue: raw)!)
  }

  func testStartWithoutZeroingIsImmediate() {
    var sequencer = RestartEffectSequencer()
    let start = DriverRestartEffect.startReplacement(request())
    let batch = sequencer.sequence([start])
    XCTAssertEqual(batch.rejections, [])
    XCTAssertEqual(batch.steps, [.startReplacement(request())])
    XCTAssertEqual(sequencer.pendingCount, 0)
  }

  func testZeroingHoldsStartUntilExactCompletion() {
    var sequencer = RestartEffectSequencer()
    let batch = sequencer.sequence([zero(), .startReplacement(request())])
    XCTAssertEqual(batch.rejections, [])
    XCTAssertEqual(batch.steps.count, 1)
    guard case .zeroRestartState(let token, let memory)? = batch.steps.first else {
      return XCTFail("expected zeroing step")
    }
    XCTAssertEqual(memory, MemoryObjectHandle(rawValue: 77)!)
    XCTAssertEqual(token.node, 10)
    XCTAssertEqual(sequencer.pendingCount, 1)

    let stale = RestartZeroingToken(
      node: token.node, memory: token.memory, generation: token.generation + 99)
    XCTAssertTrue(sequencer.zeroingFinished(stale, zeroed: true).isEmpty)
    XCTAssertEqual(sequencer.pendingCount, 1)

    let release = sequencer.zeroingFinished(token, zeroed: true)
    XCTAssertEqual(release.rejections, [])
    XCTAssertEqual(release.steps, [.startReplacement(request())])
    XCTAssertEqual(sequencer.pendingCount, 0)
  }

  func testUncertainZeroingRetriesUnderFreshTokenAndNeverReleasesEarly() {
    var sequencer = RestartEffectSequencer()
    let initial = sequencer.sequence([zero(), .startReplacement(request())])
    guard case .zeroRestartState(let first, _)? = initial.steps.first else {
      return XCTFail("expected zeroing step")
    }

    let retryBatch = sequencer.zeroingFinished(first, zeroed: false)
    XCTAssertEqual(retryBatch.steps.count, 1)
    guard case .zeroRestartState(let retry, let memory)? = retryBatch.steps.first else {
      return XCTFail("expected retry")
    }
    XCTAssertEqual(memory, first.memory)
    XCTAssertNotEqual(retry, first)
    XCTAssertGreaterThan(retry.generation, first.generation)

    XCTAssertTrue(sequencer.zeroingFinished(first, zeroed: true).isEmpty)
    XCTAssertEqual(sequencer.pendingCount, 1)
    let release = sequencer.zeroingFinished(retry, zeroed: true)
    XCTAssertEqual(release.steps, [.startReplacement(request())])
  }

  func testIndependentReplacementsInOneBatchRemainIndependent() {
    var sequencer = RestartEffectSequencer()
    let firstRequest = request(node: 10, group: 70)
    let secondRequest = request(node: 11, group: 71)
    let batch = sequencer.sequence([
      zero(77), .startReplacement(firstRequest),
      zero(78), .startReplacement(secondRequest),
    ])
    XCTAssertEqual(batch.rejections, [])
    XCTAssertEqual(batch.steps.count, 2)
    guard case .zeroRestartState(let firstToken, _)? = batch.steps.first,
      case .zeroRestartState(let secondToken, _)? = batch.steps.last
    else { return XCTFail("expected two zeroing steps") }
    XCTAssertEqual(sequencer.pendingCount, 2)

    let firstRelease = sequencer.zeroingFinished(firstToken, zeroed: true)
    XCTAssertEqual(firstRelease.steps, [.startReplacement(firstRequest)])
    XCTAssertEqual(sequencer.pendingCount, 1)
    XCTAssertNotNil(sequencer.token(for: 11))

    let secondRelease = sequencer.zeroingFinished(secondToken, zeroed: true)
    XCTAssertEqual(secondRelease.steps, [.startReplacement(secondRequest)])
    XCTAssertEqual(sequencer.pendingCount, 0)
  }

  func testDanglingZeroingEffectIsRejectedFailClosed() {
    var sequencer = RestartEffectSequencer()
    let batch = sequencer.sequence([zero()])
    XCTAssertEqual(batch.rejections, [.zeroingWithoutReplacement])
    XCTAssertTrue(batch.steps.isEmpty)
    XCTAssertEqual(sequencer.pendingCount, 0)
  }

  func testNestedZeroingAndOverlappingReplacementAreRejected() {
    var sequencer = RestartEffectSequencer()
    let batch = sequencer.sequence([
      zero(77), zero(78), .startReplacement(request()),
      zero(79), .startReplacement(request()),
    ])
    XCTAssertEqual(
      batch.rejections, [.nestedZeroingEffect, .overlappingReplacement(node: 10)])
    XCTAssertEqual(batch.steps.count, 1)
    XCTAssertEqual(sequencer.pendingCount, 1)
  }

  func testRetiredNodeNeverReleasesHeldReplacement() {
    var sequencer = RestartEffectSequencer()
    let batch = sequencer.sequence([zero(), .startReplacement(request())])
    guard case .zeroRestartState(let token, _)? = batch.steps.first else {
      return XCTFail("expected zeroing step")
    }
    XCTAssertEqual(sequencer.retire(node: 10), token)
    XCTAssertEqual(sequencer.pendingCount, 0)
    XCTAssertTrue(sequencer.zeroingFinished(token, zeroed: true).isEmpty)
  }

  func testContainmentInvocationRetriesOnlyTheExactCurrentToken() {
    var sequencer = RestartEffectSequencer()
    let lease = GroupLease(node: 10, group: 70, process: 900, epoch: 1)
    let batch = sequencer.sequence([.containDevice(lease, cause: .terminated)])
    XCTAssertEqual(batch.rejections, [])
    guard case .invokeContainment(let first, let firstLease, let cause)? = batch.steps.first
    else { return XCTFail("expected containment invocation") }
    XCTAssertEqual(firstLease, lease)
    XCTAssertEqual(cause, .terminated)
    XCTAssertEqual(sequencer.containmentCount, 1)

    XCTAssertTrue(sequencer.containmentInvocationFinished(first, accepted: true).isEmpty)
    XCTAssertEqual(sequencer.containmentCount, 1)

    let stale = RestartContainmentToken(
      group: first.group, epoch: first.epoch, generation: first.generation + 50)
    XCTAssertTrue(sequencer.containmentInvocationFinished(stale, accepted: false).isEmpty)

    let retryBatch = sequencer.containmentInvocationFinished(first, accepted: false)
    guard case .invokeContainment(let retry, let retryLease, _)? = retryBatch.steps.first
    else { return XCTFail("expected containment retry") }
    XCTAssertEqual(retryLease, lease)
    XCTAssertEqual(retry.group, first.group)
    XCTAssertEqual(retry.epoch, first.epoch)
    XCTAssertGreaterThan(retry.generation, first.generation)

    // Once the current token has moved on, the first answer is only stale
    // evidence and cannot cause a second concurrent kernel invocation.
    XCTAssertTrue(sequencer.containmentInvocationFinished(first, accepted: false).isEmpty)
    XCTAssertEqual(sequencer.retireContainment(group: lease.group, epoch: lease.epoch), retry)
    XCTAssertEqual(sequencer.containmentCount, 0)
  }

  func testRepeatedContainmentReinvokesButForeignEpochIsRejected() {
    var sequencer = RestartEffectSequencer()
    let lease = GroupLease(node: 10, group: 70, process: 900, epoch: 1)
    let first = sequencer.sequence([.containDevice(lease, cause: .terminated)])
    guard case .invokeContainment(let firstToken, _, _)? = first.steps.first else {
      return XCTFail("expected first invocation")
    }
    let repeated = sequencer.sequence([.containDevice(lease, cause: .terminated)])
    guard case .invokeContainment(let retryToken, _, _)? = repeated.steps.first else {
      return XCTFail("expected idempotent reinvocation")
    }
    XCTAssertNotEqual(retryToken, firstToken)

    let foreign = GroupLease(node: 10, group: 70, process: 901, epoch: 2)
    let overlap = sequencer.sequence([.containDevice(foreign, cause: .terminated)])
    XCTAssertEqual(overlap.rejections, [.overlappingContainment(group: 70)])
    XCTAssertTrue(overlap.steps.isEmpty)
  }
}

final class DriverRestartShellRuntimeTests: XCTestCase {
  private func bindRuntime(
    _ runtime: inout DriverRestartShellRuntime, node: UInt64 = 10,
    group: UInt64 = 70, process: UInt64 = 900
  ) -> GroupLease {
    XCTAssertTrue(runtime.addDevice(node: node, group: group).get().node == node)
    return runtime.bindDriver(
      node: node, process: process, epoch: 1, driverVersion: testVersion(),
      restartState: testHandoff(), budgetKind: .storage).get()
  }

  func testShellRuntimeSequencesOrdinaryRestartEffects() {
    var runtime = DriverRestartShellRuntime()
    let lease = bindRuntime(&runtime)

    let crash = runtime.processTerminated(process: lease.process, at: 100)
    XCTAssertEqual(crash.rejections, [])
    XCTAssertTrue(crash.steps.contains {
      if case .invokeContainment(_, let containedLease, let cause) = $0 {
        return containedLease == lease && cause == .terminated
      }
      return false
    })

    let contained = runtime.containmentFinished(group: lease.group, epoch: lease.epoch, at: 110)
    guard let startStep = contained.steps.first,
      case .startReplacement(let request) = startStep
    else { return XCTFail("expected immediate replacement start") }
    XCTAssertEqual(request.node, lease.node)
    XCTAssertEqual(request.group, lease.group)
    XCTAssertEqual(request.epochFloor, lease.epoch)
    XCTAssertTrue(contained.timerUpdate.scheduled.isEmpty)
  }

  func testRemovalRetiresPendingZeroingBeforeCompletion() throws {
    var sequencer = RestartEffectSequencer()
    let memory = MemoryObjectHandle(rawValue: 77)!
    let restart = RestartInfo(count: 1, lastFailure: "test", state: memory)
    let request = RestartReplacementRequest(
      node: 10, group: 70, epochFloor: 1, restart: restart)
    let batch = sequencer.sequence([
      .zeroRestartState(memory), .startReplacement(request)
    ])
    guard case .zeroRestartState(let token, _)? = batch.steps.first else {
      return XCTFail("expected zeroing")
    }

    var runtime = DriverRestartShellRuntime(
      core: DriverRestartRuntime(), sequencer: sequencer)
    _ = try XCTUnwrap(runtime.sequencer.token(for: 10))
    _ = runtime.deviceRemoved(node: 10, at: 500)
    XCTAssertNil(runtime.sequencer.token(for: 10))
    XCTAssertTrue(runtime.zeroingFinished(token, zeroed: true).isEmpty)
  }

  func testShellRuntimePreservesTimerAndImmediateEffectOrdering() {
    var runtime = DriverRestartShellRuntime()
    let lease = bindRuntime(&runtime)
    _ = runtime.watchdogHung(process: lease.process, at: 1_000)
    XCTAssertTrue(runtime.processTerminationConfirmed(lease: lease, at: 1_010).isEmpty)
    let firstStart = runtime.containmentFinished(group: lease.group, epoch: lease.epoch, at: 1_020)
    XCTAssertTrue(firstStart.steps.contains {
      if case .startReplacement = $0 { return true }
      return false
    })

    let replacement = GroupLease(node: lease.node, group: lease.group, process: 901, epoch: 2)
    XCTAssertTrue(
      runtime.replacementLeaseCreated(
        node: lease.node, process: replacement.process, epoch: replacement.epoch).get()
        == replacement)
    _ = runtime.replacementStartFailed(lease: replacement, processTerminated: true, at: 1_030)
    let finished = runtime.containmentFinished(
      group: lease.group, epoch: replacement.epoch, at: 1_040)
    XCTAssertEqual(finished.timerUpdate.scheduled.count, 1)
    XCTAssertEqual(finished.steps.count, 1)
    guard case .immediate(.scheduleReplacement(let node, let delay))? = finished.steps.first
    else { return XCTFail("expected schedule step") }
    XCTAssertEqual(node, lease.node)
    XCTAssertEqual(delay, 90)
  }
}

private extension Result {
  func get() -> Success {
    switch self {
    case .success(let value): return value
    case .failure(let error):
      fatalError("unexpected failure: \(error)")
    }
  }
}
