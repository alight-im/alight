import TarwinObject
import TarwinTaskCore
import XCTest

@testable import TarwinTaskLifecycle

final class LifecycleThreadStopCompletionApplicationTests: XCTestCase {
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

  func testCompletionAfterDirectKillDebitsMembershipExactlyOnce() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage),
        startMainThread(lifecycle),
        let exactResources = resources(for: lifecycle)
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      XCTAssertEqual(
        LifecycleThreadKillApplication.applyKill(
          backing: backing,
          object: fixture.threadObject,
          resources: exactResources),
        .stopRequested)

      let completed = LifecycleThreadStopCompletionApplication.completeStop(
        backing: backing,
        object: fixture.threadObject,
        resources: exactResources)
      guard case .ended(let processEmpty, let termination) = completed else {
        XCTFail("owed direct-kill completion was refused")
        return
      }
      XCTAssertTrue(processEmpty)
      XCTAssertEqual(termination?.reason, .lastThreadExited)
      XCTAssertTrue(completed.endedMembership)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 0)
      XCTAssertTrue(lifecycle.pointee.isTerminated)

      let repeated = LifecycleThreadStopCompletionApplication.completeStop(
        backing: backing,
        object: fixture.threadObject,
        resources: exactResources)
      XCTAssertEqual(repeated, .alreadyEnded)
      XCTAssertFalse(repeated.endedMembership)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 0)
    }
  }

  func testProcessTerminationStopCompletionIsQuiescenceNotASecondClaimant() throws {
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
      guard case .claimed(let effects, let sweep) = claim else {
        XCTFail("process termination did not claim death")
        return
      }
      XCTAssertEqual(sweep.stopRequests, 1)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 1)

      let completed = LifecycleThreadStopCompletionApplication.completeStop(
        backing: backing,
        object: fixture.threadObject,
        resources: exactResources)
      guard case .ended(let processEmpty, let termination) = completed else {
        XCTFail("process-termination stop completion was refused")
        return
      }
      XCTAssertTrue(processEmpty)
      XCTAssertNil(termination)
      XCTAssertTrue(completed.endedMembership)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 0)
      XCTAssertEqual(lifecycle.pointee.terminationEffects, effects)
    }
  }

  func testCompletionWithoutOwedStopCannotDebitMembership() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage),
        startMainThread(lifecycle),
        let exactResources = resources(for: lifecycle)
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)

      XCTAssertEqual(
        LifecycleThreadStopCompletionApplication.completeStop(
          backing: backing,
          object: fixture.threadObject,
          resources: exactResources),
        .badState)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 1)
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.phase, .running)

      let kill = LifecycleThreadKillApplication.applyKill(
        backing: backing,
        object: fixture.threadObject,
        resources: exactResources
      ) { _ in true }
      guard case .stoppedAtSafePoint = kill else {
        XCTFail("safe-point kill did not end inside the request")
        return
      }
      XCTAssertEqual(
        LifecycleThreadStopCompletionApplication.completeStop(
          backing: backing,
          object: fixture.threadObject,
          resources: exactResources),
        .alreadyEnded)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 0)
    }
  }

  func testCompletionFailsClosedForWrongEvidenceBeforeMutation() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      guard startMainThread(lifecycle),
        let exactResources = resources(for: lifecycle),
        let wrongResources = resources(for: lifecycle, jobOffset: 1)
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)

      XCTAssertEqual(
        LifecycleThreadStopCompletionApplication.completeStop(
          backing: backing,
          object: fixture.threadObject,
          resources: exactResources),
        .unsupported)
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage)
      else { return }
      XCTAssertEqual(
        LifecycleThreadStopCompletionApplication.completeStop(
          backing: backing,
          object: fixture.processObject,
          resources: exactResources),
        .unsupported)

      XCTAssertEqual(
        LifecycleThreadKillApplication.applyKill(
          backing: backing,
          object: fixture.threadObject,
          resources: exactResources),
        .stopRequested)
      XCTAssertEqual(
        LifecycleThreadStopCompletionApplication.completeStop(
          backing: backing,
          object: fixture.threadObject,
          resources: wrongResources),
        .inconsistentMachineState)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 1)
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.phase, .stopping)
    }
  }

  func testCompletionResolutionStaysIndexedAndRetiredGenerationIsBadState() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, jobs, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage),
        startMainThread(lifecycle),
        let exactResources = resources(for: lifecycle)
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)

      var failures = 0
      measureKernelOperations {
        for _ in 0..<256 {
          let outcome = LifecycleThreadStopCompletionApplication.completeStop(
            backing: backing,
            object: fixture.threadObject,
            resources: exactResources)
          if outcome != .badState || outcome.endedMembership { failures += 1 }
        }
      }
      XCTAssertEqual(failures, 0)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 1)

      XCTAssertEqual(
        LifecycleThreadKillApplication.applyKill(
          backing: backing,
          object: fixture.threadObject,
          resources: exactResources),
        .stopRequested)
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
        LifecycleThreadStopCompletionApplication.completeStop(
          backing: backing,
          object: fixture.threadObject,
          resources: exactResources),
        .badState)
    }
  }
}
