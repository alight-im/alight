import TarwinObject
import TarwinTaskCore
import XCTest

@testable import TarwinTaskLifecycle

final class LifecycleProcessManagementResolutionTests: XCTestCase {
  private func admitProcess(
    _ fixture: BackingStoreFixture,
    lifecycle: UnsafeMutablePointer<ProcessExecutionLifecycle>,
    storage: UnsafeMutablePointer<LifecycleTaskExecutionBackingStorage>,
    file: StaticString = #filePath,
    line: UInt = #line
  ) -> UInt32? {
    guard case .admitted(let owner) = storage.pointee.admitProcess(
      objectKoid: fixture.processKoid, lifecycle: lifecycle)
    else {
      XCTFail("process backing admission refused", file: file, line: line)
      return nil
    }
    return owner
  }

  func testSuspensionResolutionUsesExactProcessObjectAndPreservesControlOutcomes() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)

      let unadmitted = LifecycleProcessManagementResolution.setSuspended(
        backing: backing,
        object: fixture.processObject,
        suspended: true,
        authorizedWithManage: true)
      guard case .unsupported = unadmitted else {
        XCTFail("an unassociated process object reached execution backing")
        return
      }
      XCTAssertFalse(lifecycle.pointee.isSuspended)

      guard admitProcess(fixture, lifecycle: lifecycle, storage: storage) != nil else { return }

      let wrongKind = LifecycleProcessManagementResolution.setSuspended(
        backing: backing,
        object: fixture.threadObject,
        suspended: true,
        authorizedWithManage: true)
      guard case .unsupported = wrongKind else {
        XCTFail("thread object was accepted as process-control evidence")
        return
      }
      XCTAssertFalse(lifecycle.pointee.isSuspended)

      let unauthorized = LifecycleProcessManagementResolution.setSuspended(
        backing: backing,
        object: fixture.processObject,
        suspended: true,
        authorizedWithManage: false)
      guard case .outcome(let unauthorizedOutcome) = unauthorized else {
        XCTFail("associated process object did not resolve")
        return
      }
      XCTAssertEqual(unauthorizedOutcome, .unauthorized)
      XCTAssertFalse(lifecycle.pointee.isSuspended)

      let suspended = LifecycleProcessManagementResolution.setSuspended(
        backing: backing,
        object: fixture.processObject,
        suspended: true,
        authorizedWithManage: true)
      guard case .outcome(let suspendedOutcome) = suspended else {
        XCTFail("associated process object did not resolve for suspension")
        return
      }
      XCTAssertEqual(suspendedOutcome, .suspended)
      XCTAssertTrue(lifecycle.pointee.isSuspended)
      XCTAssertEqual(lifecycle.pointee.visibleState, .suspended)

      let repeated = LifecycleProcessManagementResolution.setSuspended(
        backing: backing,
        object: fixture.processObject,
        suspended: true,
        authorizedWithManage: true)
      guard case .outcome(let repeatedOutcome) = repeated else {
        XCTFail("repeated suspension did not resolve")
        return
      }
      XCTAssertEqual(repeatedOutcome, .alreadySuspended)

      let resumed = LifecycleProcessManagementResolution.setSuspended(
        backing: backing,
        object: fixture.processObject,
        suspended: false,
        authorizedWithManage: true)
      guard case .outcome(let resumedOutcome) = resumed else {
        XCTFail("associated process object did not resolve for resume")
        return
      }
      XCTAssertEqual(resumedOutcome, .resumed)
      XCTAssertFalse(lifecycle.pointee.isSuspended)
    }
  }

  func testTerminationResolutionClaimsFirstDeathAndCondemnsExactProcess() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, secondLifecycle, _, _, storage in
      guard admitProcess(fixture, lifecycle: lifecycle, storage: storage) != nil else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      guard let exactResources = ProcessResourceSummary(
        handlesToClose: 7, memoryBytesToRelease: 128 * 1024,
        observersToNotify: 3, job: lifecycle.pointee.job)
      else {
        XCTFail("resource summary construction failed")
        return
      }
      guard let wrongResources = ProcessResourceSummary(
        handlesToClose: 7, memoryBytesToRelease: 128 * 1024,
        observersToNotify: 3, job: lifecycle.pointee.job + 1)
      else {
        XCTFail("wrong-job resource summary construction failed")
        return
      }

      let wrongJob = LifecycleProcessManagementResolution.terminate(
        backing: backing,
        object: fixture.processObject,
        cause: .killedWithManage,
        terminationCode: 0,
        authorizedWithManage: true,
        resources: wrongResources)
      guard case .outcome(let wrongJobOutcome) = wrongJob else {
        XCTFail("process object did not resolve for wrong-job termination")
        return
      }
      XCTAssertEqual(wrongJobOutcome, .inconsistentProcessMembership)
      XCTAssertFalse(lifecycle.pointee.isTerminated)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 1)

      let claimed = LifecycleProcessManagementResolution.terminate(
        backing: backing,
        object: fixture.processObject,
        cause: .killedWithManage,
        terminationCode: 0,
        authorizedWithManage: true,
        resources: exactResources)
      guard case .outcome(let claim) = claimed,
        case .claimed(let effects, let sweep) = claim
      else {
        XCTFail("exact process kill claim was refused")
        return
      }
      XCTAssertEqual(effects.reason, .killedWithManage)
      XCTAssertEqual(effects.exitCode, 0)
      XCTAssertEqual(effects.handlesClosed, 7)
      XCTAssertEqual(effects.jobAccountingUpdatedFor, lifecycle.pointee.job)
      XCTAssertEqual(sweep.visited, 1)
      XCTAssertEqual(sweep.stoppedBeforeStart, 1)
      XCTAssertTrue(sweep.processEmpty)
      XCTAssertTrue(lifecycle.pointee.isTerminated)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 0)
      XCTAssertFalse(secondLifecycle.pointee.isTerminated)
      XCTAssertEqual(secondLifecycle.pointee.activeThreadCount, 1)

      let repeated = LifecycleProcessManagementResolution.terminate(
        backing: backing,
        object: fixture.processObject,
        cause: .jetsam,
        terminationCode: 0,
        authorizedWithManage: true,
        resources: exactResources)
      guard case .outcome(let repeatedOutcome) = repeated else {
        XCTFail("terminated process object no longer resolved")
        return
      }
      XCTAssertEqual(repeatedOutcome, .alreadyTerminated)
      XCTAssertEqual(lifecycle.pointee.terminationEffects, effects)
    }
  }

  func testTerminationResolutionRequiresManageAndExactObjectAssociation() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      guard admitProcess(fixture, lifecycle: lifecycle, storage: storage) != nil else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      guard let resources = ProcessResourceSummary(
        handlesToClose: 1, memoryBytesToRelease: 1,
        observersToNotify: 1, job: lifecycle.pointee.job)
      else {
        XCTFail("resource summary construction failed")
        return
      }

      let unauthorized = LifecycleProcessManagementResolution.terminate(
        backing: backing,
        object: fixture.processObject,
        cause: .killedWithManage,
        terminationCode: 0,
        authorizedWithManage: false,
        resources: resources)
      guard case .outcome(let unauthorizedOutcome) = unauthorized else {
        XCTFail("process object did not resolve for unauthorized kill")
        return
      }
      XCTAssertEqual(unauthorizedOutcome, .unauthorized)
      XCTAssertFalse(lifecycle.pointee.isTerminated)

      let wrongKind = LifecycleProcessManagementResolution.terminate(
        backing: backing,
        object: fixture.threadObject,
        cause: .killedWithManage,
        terminationCode: 0,
        authorizedWithManage: true,
        resources: resources)
      guard case .unsupported = wrongKind else {
        XCTFail("thread object was accepted as process termination evidence")
        return
      }
      XCTAssertFalse(lifecycle.pointee.isTerminated)
    }
  }

  func testWithdrawnProcessAssociationDoesNotReachLifecycleMutation() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      guard let owner = admitProcess(fixture, lifecycle: lifecycle, storage: storage)
      else { return }
      XCTAssertEqual(
        storage.pointee.withdrawProcess(objectKoid: fixture.processKoid, owner: owner),
        .removed)
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      let outcome = LifecycleProcessManagementResolution.setSuspended(
        backing: backing,
        object: fixture.processObject,
        suspended: true,
        authorizedWithManage: true)
      guard case .unsupported = outcome else {
        XCTFail("withdrawn process association reached lifecycle mutation")
        return
      }
      XCTAssertFalse(lifecycle.pointee.isSuspended)
    }
  }

  func testObjectResolvedProcessControlStaysIndexedAcrossRepeatedOperations() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      guard admitProcess(fixture, lifecycle: lifecycle, storage: storage) != nil else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      var failures = 0
      measureKernelOperations {
        for index in 0..<256 {
          let suspend = index % 2 == 0
          let outcome = LifecycleProcessManagementResolution.setSuspended(
            backing: backing,
            object: fixture.processObject,
            suspended: suspend,
            authorizedWithManage: true)
          guard case .outcome(let control) = outcome else {
            failures += 1
            continue
          }
          let expected: ProcessSuspensionControlOutcome = suspend ? .suspended : .resumed
          if control != expected { failures += 1 }
        }
      }
      XCTAssertEqual(failures, 0)
      XCTAssertFalse(lifecycle.pointee.isSuspended)
    }
  }

  func testSafePointEvidenceIsForwardedExactlyToProcessSweep() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      guard admitProcess(fixture, lifecycle: lifecycle, storage: storage) != nil else { return }
      guard case .started = lifecycle.pointee.startThread(lifecycle.pointee.mainThread) else {
        XCTFail("main thread did not start")
        return
      }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      guard let resources = ProcessResourceSummary(
        handlesToClose: 1, memoryBytesToRelease: 1,
        observersToNotify: 1, job: lifecycle.pointee.job)
      else {
        XCTFail("resource summary construction failed")
        return
      }
      var evidenceTokens: [UInt64] = []
      let claimed = LifecycleProcessManagementResolution.terminate(
        backing: backing,
        object: fixture.processObject,
        cause: .jetsam,
        terminationCode: 0,
        authorizedWithManage: true,
        resources: resources
      ) { token in
        evidenceTokens.append(token.id)
        return true
      }
      guard case .outcome(let claim) = claimed,
        case .claimed(let effects, let sweep) = claim
      else {
        XCTFail("safe-point process termination claim was refused")
        return
      }
      XCTAssertEqual(effects.reason, .jetsam)
      XCTAssertEqual(evidenceTokens, [fixture.threadKoid])
      XCTAssertEqual(sweep.visited, 1)
      XCTAssertEqual(sweep.stoppedAtSafePoint, 1)
      XCTAssertEqual(sweep.stopRequests, 0)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 0)
    }
  }
}
