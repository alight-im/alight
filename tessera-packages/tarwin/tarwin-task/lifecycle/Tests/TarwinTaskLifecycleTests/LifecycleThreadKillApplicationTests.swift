import TarwinObject
import TarwinObjectCalls
import TarwinTaskCore
import XCTest

@testable import TarwinTaskLifecycle

final class LifecycleThreadKillApplicationTests: XCTestCase {
  private func admitMainThreadAssociation(
    _ fixture: BackingStoreFixture,
    lifecycle: UnsafeMutablePointer<ProcessExecutionLifecycle>,
    storage: UnsafeMutablePointer<LifecycleTaskExecutionBackingStorage>,
    file: StaticString = #filePath,
    line: UInt = #line
  ) -> Bool {
    guard case .admitted = storage.pointee.admitProcess(
      objectKoid: fixture.processKoid, lifecycle: lifecycle)
    else {
      XCTFail("process backing admission refused", file: file, line: line)
      return false
    }
    guard case .admitted = storage.pointee.admitThread(
      objectKoid: fixture.threadKoid, ownerProcessKoid: fixture.processKoid)
    else {
      XCTFail("thread backing admission refused", file: file, line: line)
      return false
    }
    return true
  }

  private func startMainThread(
    _ lifecycle: UnsafeMutablePointer<ProcessExecutionLifecycle>,
    file: StaticString = #filePath,
    line: UInt = #line
  ) -> Bool {
    guard case .started = lifecycle.pointee.startThread(lifecycle.pointee.mainThread) else {
      XCTFail("main thread did not start", file: file, line: line)
      return false
    }
    return true
  }

  private func resources(
    for lifecycle: UnsafeMutablePointer<ProcessExecutionLifecycle>,
    jobOffset: UInt64 = 0,
    file: StaticString = #filePath,
    line: UInt = #line
  ) -> ProcessResourceSummary? {
    guard let resources = ProcessResourceSummary(
      handlesToClose: 2, memoryBytesToRelease: 4_096,
      observersToNotify: 1, job: lifecycle.pointee.job + jobOffset)
    else {
      XCTFail("resource summary construction failed", file: file, line: line)
      return nil
    }
    return resources
  }

  func testKillBeforeStartIsBadStateWithoutMutation() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage)
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      guard let exactResources = resources(for: lifecycle) else { return }

      let outcome = LifecycleThreadKillApplication.applyKill(
        backing: backing,
        object: fixture.threadObject,
        resources: exactResources)
      XCTAssertEqual(outcome, .badState)
      XCTAssertFalse(outcome.machineStopDeliveryOwed)
      XCTAssertEqual(outcome.threadApplyResult, .badState)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 1)
      XCTAssertFalse(lifecycle.pointee.isTerminated)
      XCTAssertEqual(
        lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.phase,
        .suspended)
    }
  }

  func testRunningKillOwesOneMachineStopAndRepetitionIsBadState() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, jobs, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage),
        startMainThread(lifecycle)
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      guard let exactResources = resources(for: lifecycle) else { return }

      let outcome = LifecycleThreadKillApplication.applyKill(
        backing: backing,
        object: fixture.threadObject,
        resources: exactResources)
      XCTAssertEqual(outcome, .stopRequested)
      XCTAssertTrue(outcome.machineStopDeliveryOwed)
      XCTAssertEqual(outcome.threadApplyResult, .ok)
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.phase, .stopping)

      let repeated = LifecycleThreadKillApplication.applyKill(
        backing: backing,
        object: fixture.threadObject,
        resources: exactResources)
      XCTAssertEqual(repeated, .badState)
      XCTAssertFalse(repeated.machineStopDeliveryOwed)
      XCTAssertEqual(repeated.threadApplyResult, .badState)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 1)

      guard case .ended = lifecycle.pointee.completeThreadStop(
        lifecycle.pointee.mainThread, resources: exactResources, jobs: &jobs.pointee)
      else {
        XCTFail("direct-kill safe-point completion did not end the thread")
        return
      }
      let ended = LifecycleThreadKillApplication.applyKill(
        backing: backing,
        object: fixture.threadObject,
        resources: exactResources)
      XCTAssertEqual(ended, .badState)
      XCTAssertEqual(ended.threadApplyResult, .badState)
    }
  }

  func testSafePointEvidenceEndsInsideRequestWithoutMachineStopDebt() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage),
        startMainThread(lifecycle)
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      guard let exactResources = resources(for: lifecycle) else { return }
      var evidenceTokens: [UInt64] = []

      let outcome = LifecycleThreadKillApplication.applyKill(
        backing: backing,
        object: fixture.threadObject,
        resources: exactResources
      ) { token in
        evidenceTokens.append(token.id)
        return true
      }
      guard case .stoppedAtSafePoint(let processEmpty, let termination) = outcome else {
        XCTFail("safe-point kill did not complete membership inside the request")
        return
      }
      XCTAssertTrue(processEmpty)
      XCTAssertEqual(termination?.reason, .lastThreadExited)
      XCTAssertEqual(evidenceTokens, [fixture.threadKoid])
      XCTAssertFalse(outcome.machineStopDeliveryOwed)
      XCTAssertEqual(outcome.threadApplyResult, .ok)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 0)
    }
  }

  func testKillOfThreadInExitingProcessIsBadStateWithoutMutation() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage),
        startMainThread(lifecycle),
        let exactResources = resources(for: lifecycle)
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      let claim = LifecycleProcessControlApplication.applyTermination(
        backing: backing,
        object: fixture.processObject,
        cause: .killedWithManage,
        terminationCode: 0,
        authorizedWithManage: true,
        resources: exactResources)
      guard case .claimed(_, let sweep) = claim else {
        XCTFail("process termination did not claim death")
        return
      }
      XCTAssertEqual(sweep.stopRequests, 1)

      let outcome = LifecycleThreadKillApplication.applyKill(
        backing: backing,
        object: fixture.threadObject,
        resources: exactResources)
      XCTAssertEqual(outcome, .badState)
      XCTAssertFalse(outcome.machineStopDeliveryOwed)
      XCTAssertEqual(outcome.threadApplyResult, .badState)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 1)
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.phase, .stopping)
    }
  }

  func testKillApplicationFailsClosedForWrongEvidenceBeforeMutation() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      guard let exactResources = resources(for: lifecycle),
        let wrongResources = resources(for: lifecycle, jobOffset: 1)
      else { return }

      let unassociated = LifecycleThreadKillApplication.applyKill(
        backing: backing,
        object: fixture.threadObject,
        resources: exactResources)
      XCTAssertEqual(unassociated, .unsupported)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 1)

      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage)
      else { return }
      let wrongKind = LifecycleThreadKillApplication.applyKill(
        backing: backing,
        object: fixture.processObject,
        resources: exactResources)
      XCTAssertEqual(wrongKind, .unsupported)

      let wrongJob = LifecycleThreadKillApplication.applyKill(
        backing: backing,
        object: fixture.threadObject,
        resources: wrongResources)
      XCTAssertEqual(wrongJob, .inconsistentMachineState)
      XCTAssertEqual(wrongJob.threadApplyResult, .unsupported)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 1)
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.phase, .suspended)
    }
  }

  func testRetiredGenerationIsBadStateAndRepeatedKillStaysIndexed() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, jobs, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage),
        startMainThread(lifecycle)
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      guard let exactResources = resources(for: lifecycle) else { return }
      XCTAssertEqual(
        LifecycleThreadKillApplication.applyKill(
          backing: backing,
          object: fixture.threadObject,
          resources: exactResources),
        .stopRequested)

      var failures = 0
      measureKernelOperations {
        for _ in 0..<256 {
          let repeated = LifecycleThreadKillApplication.applyKill(
            backing: backing,
            object: fixture.threadObject,
            resources: exactResources)
          if repeated != .badState || repeated.machineStopDeliveryOwed {
            failures += 1
          }
        }
      }
      XCTAssertEqual(failures, 0)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 1)

      guard case .ended = lifecycle.pointee.completeThreadStop(
        lifecycle.pointee.mainThread, resources: exactResources, jobs: &jobs.pointee)
      else {
        XCTFail("direct-kill completion did not end the thread")
        return
      }
      let retired = lifecycle.pointee.drainEndedThreads(maximum: 1) { token in
        token == lifecycle.pointee.mainThread
      }
      XCTAssertEqual(retired.retired, 1)
      XCTAssertEqual(
        LifecycleThreadKillApplication.applyKill(
          backing: backing,
          object: fixture.threadObject,
          resources: exactResources),
        .badState)
    }
  }
}
