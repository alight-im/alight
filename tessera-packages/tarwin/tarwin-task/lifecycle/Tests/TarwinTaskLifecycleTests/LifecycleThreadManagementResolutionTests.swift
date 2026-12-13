import TarwinObject
import TarwinTaskCore
import XCTest

@testable import TarwinTaskLifecycle

final class LifecycleThreadManagementResolutionTests: XCTestCase {
  private func admitMainThreadAssociation(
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
    guard storage.pointee.admitThread(
      objectKoid: fixture.threadKoid, ownerProcessKoid: fixture.processKoid) == .admitted
    else {
      XCTFail("thread association admission refused", file: file, line: line)
      return nil
    }
    return owner
  }

  func testQoSResolutionCommitsAndRestoresThroughExactThreadObject() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      var preAdmissionMutations = 0
      let unadmitted = LifecycleThreadManagementResolution.transactQoS(
        backing: backing,
        object: fixture.threadObject,
        qos: 4
      ) { _, _, _ in
        preAdmissionMutations += 1
        return (result: false, commit: true)
      }
      guard case .unsupported = unadmitted else {
        XCTFail("an unassociated thread object reached execution backing")
        return
      }
      XCTAssertEqual(preAdmissionMutations, 0)

      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage) != nil
      else { return }
      var mutations: [(thread: UInt64, old: UInt8, replacement: UInt8)] = []

      let refused = LifecycleThreadManagementResolution.transactQoS(
        backing: backing,
        object: fixture.threadObject,
        qos: 4
      ) { token, old, replacement in
        mutations.append((token.id, old, replacement))
        return (result: 91, commit: false)
      }
      guard case .outcome(let refusedOutcome) = refused,
        case .mutationRefused(let refusalEvidence) = refusedOutcome
      else {
        XCTFail("object-resolved QoS refusal did not preserve scheduler evidence")
        return
      }
      XCTAssertEqual(refusalEvidence, 91)
      XCTAssertEqual(mutations.count, 1)
      XCTAssertEqual(mutations.first?.thread, fixture.threadKoid)
      XCTAssertEqual(mutations.first?.old, 2)
      XCTAssertEqual(mutations.first?.replacement, 4)
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.requestedQoS, 2)

      let committed = LifecycleThreadManagementResolution.transactQoS(
        backing: backing,
        object: fixture.threadObject,
        qos: 4
      ) { token, old, replacement in
        mutations.append((token.id, old, replacement))
        return (result: 92, commit: true)
      }
      guard case .outcome(let committedOutcome) = committed,
        case .committed(let commitEvidence, let installed) = committedOutcome
      else {
        XCTFail("object-resolved QoS commit was refused")
        return
      }
      XCTAssertEqual(commitEvidence, 92)
      XCTAssertEqual(installed, 4)
      XCTAssertEqual(mutations.count, 2)
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.requestedQoS, 4)

      let wrongKind = LifecycleThreadManagementResolution.transactQoS(
        backing: backing,
        object: fixture.processObject,
        qos: 1
      ) { _, _, _ in
        (result: 93, commit: true)
      }
      guard case .unsupported = wrongKind else {
        XCTFail("process object was accepted as thread-control evidence")
        return
      }
      XCTAssertEqual(mutations.count, 2)
    }
  }

  func testWithdrawnThreadAssociationDoesNotReachLifecycleMutation() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage) != nil
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      XCTAssertEqual(
        storage.pointee.withdrawThread(
          objectKoid: fixture.threadKoid, ownerProcessKoid: fixture.processKoid),
        .removed)
      var mutations = 0
      let outcome = LifecycleThreadManagementResolution.transactQoS(
        backing: backing,
        object: fixture.threadObject,
        qos: 4
      ) { _, _, _ in
        mutations += 1
        return (result: false, commit: true)
      }
      guard case .unsupported = outcome else {
        XCTFail("withdrawn thread association reached lifecycle mutation")
        return
      }
      XCTAssertEqual(mutations, 0)
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.requestedQoS, 2)
    }
  }

  func testSchedulingResolutionValidatesBeforeMutationAndCommitsExactEvidence() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage) != nil
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      var mutations = 0

      let invalid = LifecycleThreadManagementResolution.transactScheduling(
        backing: backing,
        object: fixture.threadObject,
        relativePriority: 16,
        requestedSlice: 3_000_000
      ) { _, _, _ in
        mutations += 1
        return (result: 94, commit: true)
      }
      guard case .outcome(let invalidOutcome) = invalid,
        case .invalidScheduling(.priorityAboveMaximum(16)) = invalidOutcome
      else {
        XCTFail("invalid scheduling input was not refused before scheduler mutation")
        return
      }
      XCTAssertEqual(mutations, 0)

      let committed = LifecycleThreadManagementResolution.transactScheduling(
        backing: backing,
        object: fixture.threadObject,
        relativePriority: -5,
        requestedSlice: 7_000_000
      ) { token, old, replacement in
        mutations += 1
        XCTAssertEqual(token.id, fixture.threadKoid)
        XCTAssertEqual(old, .default)
        XCTAssertEqual(replacement.relativePriority, -5)
        XCTAssertEqual(replacement.requestedSlice, 7_000_000)
        return (result: 95, commit: true)
      }
      guard case .outcome(let outcome) = committed,
        case .committed(let evidence, let contract) = outcome
      else {
        XCTFail("object-resolved scheduling transaction was refused")
        return
      }
      XCTAssertEqual(evidence, 95)
      XCTAssertEqual(contract.relativePriority, -5)
      XCTAssertEqual(mutations, 1)
      XCTAssertEqual(
        lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.scheduling,
        contract)
    }
  }

  func testRealtimeResolutionInstallsAndRevokesThroughOneAssociation() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore(entitlements: TarwinEntitlement.schedulingRealtime) {
      lifecycle, _, jobs, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage) != nil
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      var schedulerContracts: [(thread: UInt64, reservation: UInt64)] = []

      let installed = LifecycleThreadManagementResolution.transactRealtime(
        backing: backing,
        object: fixture.threadObject,
        replacing: 0,
        period: 10_000_000,
        computation: 2_000_000,
        constraint: 5_000_000
      ) { token, contract in
        schedulerContracts.append((token.id, contract.reservationPpb))
        return (result: 96, commit: true)
      }
      guard case .outcome(let installOutcome) = installed,
        case .committed(let installEvidence, let contract) = installOutcome
      else {
        XCTFail("object-resolved realtime installation was refused")
        return
      }
      XCTAssertEqual(installEvidence, 96)
      XCTAssertEqual(schedulerContracts.count, 1)
      XCTAssertEqual(schedulerContracts.first?.thread, fixture.threadKoid)
      XCTAssertEqual(schedulerContracts.first?.reservation, contract.reservationPpb)
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.realtime, contract)
      XCTAssertEqual(jobs.pointee.realtimeUsedPpb(for: lifecycle.pointee.job), contract.reservationPpb)

      let revoked = LifecycleThreadManagementResolution.transactRealtimeRevocation(
        backing: backing,
        object: fixture.threadObject
      ) { token, revokedContract in
        schedulerContracts.append((token.id, revokedContract.reservationPpb))
        return (result: 97, commit: true)
      }
      guard case .outcome(let revokeOutcome) = revoked,
        case .committed(let revokeEvidence, let reservation) = revokeOutcome
      else {
        XCTFail("object-resolved realtime revocation was refused")
        return
      }
      XCTAssertEqual(revokeEvidence, 97)
      XCTAssertEqual(reservation, contract.reservationPpb)
      XCTAssertEqual(schedulerContracts.count, 2)
      XCTAssertNil(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.realtime)
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.requestedQoS, 4)
      XCTAssertEqual(jobs.pointee.realtimeUsedPpb(for: lifecycle.pointee.job), 0)
    }
  }

  func testRequestStopResolutionPreservesExactKillEvidence() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, jobs, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage) != nil
      else { return }
      guard case .started = lifecycle.pointee.startThread(lifecycle.pointee.mainThread) else {
        XCTFail("main thread did not start")
        return
      }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      let exactResources = ProcessResourceSummary(
        handlesToClose: 1, memoryBytesToRelease: 1,
        observersToNotify: 1, job: lifecycle.pointee.job)!

      let stopped = LifecycleThreadManagementResolution.requestStop(
        backing: backing,
        object: fixture.threadObject,
        resources: exactResources)
      guard case .outcome(let outcome) = stopped else {
        XCTFail("thread object did not resolve for direct kill")
        return
      }
      XCTAssertEqual(outcome, .stopRequested)
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.phase, .stopping)

      let repeated = LifecycleThreadManagementResolution.requestStop(
        backing: backing,
        object: fixture.threadObject,
        resources: exactResources)
      guard case .outcome(let repeatedOutcome) = repeated else {
        XCTFail("repeated direct kill did not resolve the thread object")
        return
      }
      XCTAssertEqual(repeatedOutcome, .alreadyStopping)

      guard case .ended = lifecycle.pointee.completeThreadStop(
        lifecycle.pointee.mainThread, resources: exactResources, jobs: &jobs.pointee)
      else {
        XCTFail("direct-kill safe-point completion did not end the thread")
        return
      }
      let retired = lifecycle.pointee.drainEndedThreads(maximum: 1) { token in
        token == lifecycle.pointee.mainThread
      }
      XCTAssertEqual(retired.retired, 1)
      XCTAssertNil(lifecycle.pointee.threadToken(forObjectID: fixture.threadKoid))

      let retiredGeneration = LifecycleThreadManagementResolution.requestStop(
        backing: backing,
        object: fixture.threadObject,
        resources: exactResources)
      guard case .badState = retiredGeneration else {
        XCTFail("retired thread generation did not resolve as bad state")
        return
      }
    }
  }

  func testObjectResolvedMutationsStayIndexedAcrossRepeatedControlOperations() throws {
    let fixture = try BackingStoreFixture()
    try fixture.withStore { lifecycle, _, _, _, storage in
      guard admitMainThreadAssociation(fixture, lifecycle: lifecycle, storage: storage) != nil
      else { return }
      let backing = LifecycleTaskExecutionBackingStore(storage: storage)
      var mutations = 0
      var failures = 0
      measureKernelOperations {
        for index in 0..<256 {
          let qos = UInt8(index % 5)
          let outcome = LifecycleThreadManagementResolution.transactQoS(
            backing: backing,
            object: fixture.threadObject,
            qos: qos
          ) { token, _, replacement in
            mutations += 1
            guard token.id == fixture.threadKoid, replacement == qos else {
              return (result: false, commit: false)
            }
            return (result: true, commit: true)
          }
          guard case .outcome(let transaction) = outcome,
            case .committed(let evidence, _) = transaction,
            evidence
          else {
            failures += 1
            continue
          }
        }
      }
      XCTAssertEqual(failures, 0)
      XCTAssertEqual(mutations, 2_560)
      XCTAssertEqual(lifecycle.pointee.threadSnapshot(of: lifecycle.pointee.mainThread)?.requestedQoS, 0)
    }
  }
}
