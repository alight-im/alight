import TarwinTaskCore
import XCTest

@testable import TarwinTaskLifecycle

final class LifecycleProcessControlApplicationTests: XCTestCase {
  private func admitProcess(
    _ fixture: BackingStoreFixture,
    lifecycle: UnsafeMutablePointer<ProcessExecutionLifecycle>,
    storage: UnsafeMutablePointer<LifecycleTaskExecutionBackingStorage>,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    guard case .admitted = storage.pointee.admitProcess(
      objectKoid: fixture.processKoid, lifecycle: lifecycle)
    else {
      XCTFail("process backing admission refused", file: file, line: line)
      return
    }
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

  func testSuspensionApplicationPreservesEdgeRepetitionAuthorityAndDeathOutcomes() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      XCTAssertEqual(
        LifecycleProcessControlApplication.applySuspension(
          backing: backing, object: fixture.processObject,
          suspended: true, authorizedWithManage: true),
        .unsupported)

      admitProcess(fixture, lifecycle: lifecycle, storage: storage)
      XCTAssertEqual(
        LifecycleProcessControlApplication.applySuspension(
          backing: backing, object: fixture.processObject,
          suspended: true, authorizedWithManage: false),
        .denied)
      XCTAssertFalse(lifecycle.pointee.isSuspended)

      let applied = LifecycleProcessControlApplication.applySuspension(
        backing: backing, object: fixture.processObject,
        suspended: true, authorizedWithManage: true)
      XCTAssertEqual(applied, .applied)
      XCTAssertTrue(applied.objectControlSuccess)
      XCTAssertTrue(lifecycle.pointee.isSuspended)

      let repeated = LifecycleProcessControlApplication.applySuspension(
        backing: backing, object: fixture.processObject,
        suspended: true, authorizedWithManage: true)
      XCTAssertEqual(repeated, .alreadyApplied)
      XCTAssertTrue(repeated.objectControlSuccess)

      let resumed = LifecycleProcessControlApplication.applySuspension(
        backing: backing, object: fixture.processObject,
        suspended: false, authorizedWithManage: true)
      XCTAssertEqual(resumed, .applied)
      XCTAssertFalse(lifecycle.pointee.isSuspended)

      guard let exactResources = resources(for: lifecycle) else { return }
      guard case .claimed = LifecycleProcessControlApplication.applyTermination(
        backing: backing,
        object: fixture.processObject,
        cause: .killedWithManage,
        terminationCode: 0,
        authorizedWithManage: true,
        resources: exactResources)
      else {
        XCTFail("process termination did not claim death")
        return
      }
      let dead = LifecycleProcessControlApplication.applySuspension(
        backing: backing, object: fixture.processObject,
        suspended: true, authorizedWithManage: true)
      XCTAssertEqual(dead, .badState)
      XCTAssertFalse(dead.objectControlSuccess)
    }
  }

  func testTerminationApplicationPreservesExactClaimAndRefusalEvidence() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      admitProcess(fixture, lifecycle: lifecycle, storage: storage)
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      guard let exactResources = resources(for: lifecycle),
        let wrongResources = resources(for: lifecycle, jobOffset: 1)
      else { return }

      XCTAssertEqual(
        LifecycleProcessControlApplication.applyTermination(
          backing: backing,
          object: fixture.processObject,
          cause: .killedWithManage,
          terminationCode: 0,
          authorizedWithManage: false,
          resources: exactResources),
        .denied)
      XCTAssertFalse(lifecycle.pointee.isTerminated)

      XCTAssertEqual(
        LifecycleProcessControlApplication.applyTermination(
          backing: backing,
          object: fixture.processObject,
          cause: .killedWithManage,
          terminationCode: 0,
          authorizedWithManage: true,
          resources: wrongResources),
        .inconsistentMachineState)
      XCTAssertFalse(lifecycle.pointee.isTerminated)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 1)

      let claimed = LifecycleProcessControlApplication.applyTermination(
        backing: backing,
        object: fixture.processObject,
        cause: .killedWithManage,
        terminationCode: 0,
        authorizedWithManage: true,
        resources: exactResources)
      guard case .claimed(let effects, let sweep) = claimed else {
        XCTFail("process kill did not produce exact claim evidence")
        return
      }
      XCTAssertTrue(claimed.objectControlSuccess)
      XCTAssertEqual(effects.reason, .killedWithManage)
      XCTAssertEqual(effects.handlesClosed, exactResources.handlesToClose)
      XCTAssertEqual(sweep.visited, 1)
      XCTAssertEqual(sweep.stoppedBeforeStart, 1)
      XCTAssertTrue(lifecycle.pointee.isTerminated)

      let repeated = LifecycleProcessControlApplication.applyTermination(
        backing: backing,
        object: fixture.processObject,
        cause: .killedWithManage,
        terminationCode: 0,
        authorizedWithManage: true,
        resources: exactResources)
      XCTAssertEqual(repeated, .alreadyTerminated)
      XCTAssertTrue(repeated.objectControlSuccess)
      XCTAssertEqual(lifecycle.pointee.terminationEffects, effects)
    }
  }

  func testTerminationApplicationKeepsSafePointEvidenceOutsideBacking() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      admitProcess(fixture, lifecycle: lifecycle, storage: storage)
      guard case .started = lifecycle.pointee.startThread(lifecycle.pointee.mainThread) else {
        XCTFail("main thread did not start")
        return
      }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      guard let exactResources = resources(for: lifecycle) else { return }
      var evidenceTokens: [UInt64] = []
      let outcome = LifecycleProcessControlApplication.applyTermination(
        backing: backing,
        object: fixture.processObject,
        cause: .crashed,
        terminationCode: 41,
        authorizedWithManage: true,
        resources: exactResources
      ) { token in
        evidenceTokens.append(token.id)
        return true
      }
      guard case .claimed(let effects, let sweep) = outcome else {
        XCTFail("crash termination did not produce exact claim evidence")
        return
      }
      XCTAssertEqual(effects.reason, .crashed)
      XCTAssertEqual(effects.exitCode, 41)
      XCTAssertEqual(evidenceTokens, [fixture.threadKoid])
      XCTAssertEqual(sweep.stoppedAtSafePoint, 1)
      XCTAssertEqual(lifecycle.pointee.activeThreadCount, 0)
    }
  }
}
