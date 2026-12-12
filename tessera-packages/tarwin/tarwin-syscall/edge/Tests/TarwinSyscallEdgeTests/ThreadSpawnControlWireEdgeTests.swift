import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class ThreadSpawnControlWireEdgeTests: XCTestCase {
  private let machine = ThreadSpawnLayoutMachineFacts(
    pageBytes: 0x4000, defaultStackBytes: 0x8_0000,
    userRange: 0x1000..<0x8000_0000_0000)

  private func options(qos: UInt32 = 2, flags: UInt32 = 0) -> ThreadSpawnOptionsWireFacts {
    ThreadSpawnOptionsWireFacts(
      stackSize: 0x2_0001, guardSize: 0, qos: qos, flags: flags,
      nameAddress: 0x5000, nameByteCount: 4)
  }

  private func evidence() -> ThreadSpawnControlEvidence {
    ThreadSpawnControlEvidence(
      precheckJobMaximumQos: 4,
      realtimeEntitled: false,
      threadSpaceBound: true,
      mint: .minted(threadKoid: 71),
      region: .reserved(base: 0x1_0000),
      preparation: .ready,
      admissionJobMaximumQos: 3,
      admission: .added,
      handleInstallation: .installed(name: 0x4321),
      start: .started)
  }

  private func plan(
    qos: UInt32 = 2, flags: UInt32 = 0,
    mutate: (inout ThreadSpawnControlEvidence) -> Void = { _ in }
  ) -> ThreadSpawnControlPlan {
    var input = evidence()
    mutate(&input)
    return assessThreadSpawnControlWire(
      options: options(qos: qos, flags: flags), machine: machine, evidence: input)
  }

  func testLayoutRoundsSizesAndAppliesTheArchitectureIndependentGuardFloor() {
    XCTAssertEqual(
      assessThreadSpawnRegionLayout(stackSize: 1, guardSize: 0, machine: machine),
      ThreadSpawnRegionLayoutFacts(guardBytes: 0x1_0000, stackBytes: 0x4000, controlBytes: 0x4000))
    XCTAssertEqual(
      assessThreadSpawnRegionLayout(stackSize: 0x4001, guardSize: 0x2_0000, machine: machine),
      ThreadSpawnRegionLayoutFacts(guardBytes: 0x2_0000, stackBytes: 0x8000, controlBytes: 0x4000))
    XCTAssertNil(
      assessThreadSpawnRegionLayout(
        stackSize: UInt64.max, guardSize: 0, machine: machine))
  }

  func testSuccessUsesRequestedClassLoweredByTheAdmissionTimeCeiling() {
    let result = plan(qos: 4)
    guard case .spawned(let spawned) = result.outcome else {
      XCTFail("valid spawn evidence was refused: \(result.outcome)")
      return
    }
    XCTAssertEqual(spawned.handle, 0x4321)
    XCTAssertEqual(spawned.threadKoid, 71)
    XCTAssertEqual(spawned.initialQos, 3)
    XCTAssertEqual(spawned.stackBase, 0x2_0000)
    XCTAssertEqual(spawned.threadControlBlock, 0x4_4000)
    XCTAssertEqual(
      result.steps,
      [
        .validateFrozenSpawnInput, .evaluateThreadRegionLayout,
        .inspectJobPolicyAndRealtimeEntitlement, .inspectThreadSpace,
        .mintThreadObject, .publishDiagnosticName, .reserveThreadRegion,
        .constructThreadLaunch, .prepareThreadMachineContext,
        .selectRequestedQos, .admitThread, .installThreadHandle,
        .publishThreadStart, .notifyScheduler,
      ])
  }

  func testDetachedSuccessInstallsNoHandleAndReturnsZero() {
    let result = plan(flags: 1) {
      $0.handleInstallation = .limit
    }
    guard case .spawned(let spawned) = result.outcome else {
      XCTFail("detached spawn must not consult handle evidence: \(result.outcome)")
      return
    }
    XCTAssertEqual(spawned.handle, 0)
    XCTAssertFalse(result.steps.contains(.installThreadHandle))
  }

  func testLayoutAndPolicyRefusalsPrecedeEveryAllocation() {
    let missingPolicy = plan {
      $0.precheckJobMaximumQos = nil
      $0.threadSpaceBound = false
    }
    XCTAssertEqual(missingPolicy.outcome, .refused(.invalidArgument))
    XCTAssertEqual(
      missingPolicy.steps,
      [
        .validateFrozenSpawnInput, .evaluateThreadRegionLayout,
        .inspectJobPolicyAndRealtimeEntitlement,
      ])

    let denied = plan(qos: 5) { $0.precheckJobMaximumQos = 4 }
    XCTAssertEqual(denied.outcome, .refused(.accessDenied))
    XCTAssertFalse(denied.steps.contains(.mintThreadObject))

    let unentitled = plan(qos: 5) {
      $0.precheckJobMaximumQos = 5
      $0.realtimeEntitled = false
    }
    XCTAssertEqual(unentitled.outcome, .refused(.notEntitled))
    let entitled = plan(qos: 5) {
      $0.precheckJobMaximumQos = 5
      $0.realtimeEntitled = true
    }
    XCTAssertEqual(entitled.outcome, .refused(.unsupported))
    XCTAssertFalse(entitled.steps.contains(.inspectThreadSpace))
  }

  func testMintFailurePrecedesRegionReservation() {
    for (mint, error) in [
      (ThreadObjectMintControlEvidence.ownerTerminated, SyscallErrorCode.badState),
      (.unavailable, .outOfMemory),
    ] {
      let result = plan {
        $0.mint = mint
        $0.region = .outOfMemory
      }
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertFalse(result.steps.contains(.reserveThreadRegion))
    }
  }

  func testRegionFailureUnmintsAndHasNoRegistryRollback() {
    for (region, error) in [
      (ThreadSpawnRegionEvidence.invalidArgument, SyscallErrorCode.invalidArgument),
      (.outOfMemory, .outOfMemory),
    ] {
      let result = plan { $0.region = region }
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertEqual(
        Array(result.steps.suffix(2)), [.reserveThreadRegion, .unmintThreadObject])
      XCTAssertFalse(result.steps.contains(.releaseThreadRegion))
      XCTAssertFalse(result.steps.contains(.admitThread))
    }
  }

  func testPreparationFailureUnmintsThenReleasesRegion() {
    for (preparation, error) in [
      (ThreadMachinePreparationEvidence.invalidArgument, SyscallErrorCode.invalidArgument),
      (.outOfMemory, .outOfMemory),
    ] {
      let result = plan { $0.preparation = preparation }
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertEqual(
        Array(result.steps.suffix(3)),
        [.prepareThreadMachineContext, .unmintThreadObject, .releaseThreadRegion])
      XCTAssertFalse(result.steps.contains(.discardThreadMachineContext))
    }
  }

  func testAdmissionFailureDiscardsContextThenReleasesRegionWithoutCancelJoin() {
    for (admission, error) in [
      (ThreadAdmissionControlEvidence.quota, SyscallErrorCode.quotaExceeded),
      (.noSpace, .outOfMemory),
      (.invalid, .badState),
      (.denied, .badState),
    ] {
      let result = plan { $0.admission = admission }
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertEqual(
        Array(result.steps.suffix(4)),
        [
          .selectRequestedQos, .admitThread, .discardThreadMachineContext,
          .releaseThreadRegion,
        ])
      XCTAssertFalse(result.steps.contains(.cancelThreadJoin))
    }
  }

  func testHandleFailureCancelsJoinBeforeDiscardAndRegionRelease() {
    for (installation, error) in [
      (ThreadHandleInstallationControlEvidence.limit, SyscallErrorCode.quotaExceeded),
      (.invalidHandle, .badState),
      (.accessDenied, .badState),
    ] {
      let result = plan { $0.handleInstallation = installation }
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertEqual(
        Array(result.steps.suffix(5)),
        [
          .admitThread, .installThreadHandle, .cancelThreadJoin,
          .discardThreadMachineContext, .releaseThreadRegion,
        ])
    }
  }

  func testAttachedStartFailureClosesHandleBeforeJoinRollback() {
    let result = plan { $0.start = .processExiting }
    XCTAssertEqual(result.outcome, .refused(.badState))
    XCTAssertEqual(
      Array(result.steps.suffix(6)),
      [
        .installThreadHandle, .publishThreadStart, .closeInstalledThreadHandle,
        .cancelThreadJoin, .discardThreadMachineContext, .releaseThreadRegion,
      ])
    XCTAssertFalse(result.steps.contains(.notifyScheduler))
  }

  func testDetachedStartFailureHasNoHandleClose() {
    let result = plan(flags: 1) { $0.start = .processExiting }
    XCTAssertEqual(result.outcome, .refused(.badState))
    XCTAssertFalse(result.steps.contains(.installThreadHandle))
    XCTAssertFalse(result.steps.contains(.closeInstalledThreadHandle))
    XCTAssertEqual(
      Array(result.steps.suffix(5)),
      [
        .admitThread, .publishThreadStart, .cancelThreadJoin,
        .discardThreadMachineContext, .releaseThreadRegion,
      ])
  }
}
