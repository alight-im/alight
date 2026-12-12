import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class ThreadCreationControlWireEdgeTests: XCTestCase {
  private func evidence() -> ThreadCreationControlEvidence {
    ThreadCreationControlEvidence(
      threadSpaceBound: true,
      mint: .minted(threadKoid: 61),
      preparation: .ready,
      creatorQos: 3,
      jobMaximumQos: 4,
      admission: .added,
      handleInstallation: .installed(name: 0x1234))
  }

  private func plan(
    mutate: (inout ThreadCreationControlEvidence) -> Void = { _ in }
  ) -> ThreadCreationControlPlan {
    var input = evidence()
    mutate(&input)
    return assessThreadCreationControlWire(evidence: input)
  }

  private let successSteps: [ThreadCreationControlStep] = [
    .validateFrozenLaunchInput, .inspectThreadSpace, .mintThreadObject,
    .prepareThreadMachineContext, .selectInheritedQos, .admitThread,
    .installThreadHandle,
  ]

  func testCreationSuccessUsesExactInheritanceCeilingAndStepOrder() {
    let result = plan()
    XCTAssertEqual(result.steps, successSteps)
    XCTAssertEqual(
      result.outcome,
      .created(ThreadCreationControlSuccess(handle: 0x1234, threadKoid: 61, initialQos: 3)))
  }

  func testCreationInheritanceNeverCarriesRealtimeAndJobCeilingCanLowerFurther() {
    let realtime = plan {
      $0.creatorQos = 5
      $0.jobMaximumQos = 4
    }
    guard case .created(let inherited) = realtime.outcome else {
      XCTFail("valid realtime-inheritance evidence was refused: \(realtime.outcome)")
      return
    }
    XCTAssertEqual(inherited.initialQos, 4)

    let lowered = plan {
      $0.creatorQos = 3
      $0.jobMaximumQos = 1
    }
    guard case .created(let low) = lowered.outcome else {
      XCTFail("valid lowered evidence was refused: \(lowered.outcome)")
      return
    }
    XCTAssertEqual(low.initialQos, 1)

    let missing = plan {
      $0.creatorQos = nil
      $0.jobMaximumQos = nil
    }
    guard case .created(let ordinary) = missing.outcome else {
      XCTFail("valid default evidence was refused: \(missing.outcome)")
      return
    }
    XCTAssertEqual(ordinary.initialQos, 2)
  }

  func testUnboundThreadSpacePrecedesMint() {
    let result = plan {
      $0.threadSpaceBound = false
      $0.mint = .unavailable
    }
    XCTAssertEqual(result.outcome, .refused(.outOfMemory))
    XCTAssertEqual(result.steps, [.validateFrozenLaunchInput, .inspectThreadSpace])
  }

  func testMintEvidencePrecedesMachinePreparation() {
    for (mint, error) in [
      (ThreadObjectMintControlEvidence.ownerTerminated, SyscallErrorCode.badState),
      (.unavailable, .outOfMemory),
    ] {
      let result = plan {
        $0.mint = mint
        $0.preparation = .outOfMemory
      }
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertEqual(
        result.steps,
        [.validateFrozenLaunchInput, .inspectThreadSpace, .mintThreadObject])
    }
  }

  func testMachinePreparationFailureUnmintsWithoutRegistryRollback() {
    for (preparation, error) in [
      (ThreadMachinePreparationEvidence.invalidArgument, SyscallErrorCode.invalidArgument),
      (.outOfMemory, .outOfMemory),
    ] {
      let result = plan { $0.preparation = preparation }
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertEqual(
        Array(result.steps.suffix(2)), [.prepareThreadMachineContext, .unmintThreadObject])
      XCTAssertFalse(result.steps.contains(.admitThread))
      XCTAssertFalse(result.steps.contains(.discardThreadMachineContext))
    }
  }

  func testAdmissionFailureDiscardsPreparedContextWithoutCancelJoin() {
    for (admission, error) in [
      (ThreadAdmissionControlEvidence.quota, SyscallErrorCode.quotaExceeded),
      (.noSpace, .outOfMemory),
      (.invalid, .badState),
      (.denied, .badState),
    ] {
      let result = plan { $0.admission = admission }
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertEqual(
        Array(result.steps.suffix(3)),
        [.admitThread, .discardThreadMachineContext].prependedForTest(with: .selectInheritedQos))
      XCTAssertFalse(result.steps.contains(.cancelThreadJoin))
      XCTAssertFalse(result.steps.contains(.installThreadHandle))
    }
  }

  func testHandleFailureCancelsAdmissionBeforeDiscardingContext() {
    for (installation, error) in [
      (ThreadHandleInstallationControlEvidence.limit, SyscallErrorCode.quotaExceeded),
      (.invalidHandle, .badState),
      (.accessDenied, .badState),
    ] {
      let result = plan { $0.handleInstallation = installation }
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertEqual(
        Array(result.steps.suffix(4)),
        [
          .installThreadHandle, .cancelThreadJoin, .discardThreadMachineContext,
        ].prependedForTest(with: .admitThread))
    }
  }

  func testThreadStartHandleEvidencePrecedesRegistryEvidence() {
    for (resolution, error) in [
      (TaskHandleResolutionEvidence.missing, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.lackingRights, .accessDenied),
    ] {
      let result = assessThreadStartControlWire(
        resolution: resolution, target: .startable(threadKoid: 61))
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertEqual(result.steps, [.resolveThreadHandle])
    }
  }

  func testEveryNonstartableRegisteredStateIsBadStateWithoutNotification() {
    for target in [
      ThreadStartTargetControlEvidence.notInCallingProcess,
      .missingLaunch,
      .alreadyStartedOrTerminated,
      .processExiting,
      .returnGateTerminated,
    ] {
      let result = assessThreadStartControlWire(
        resolution: .present(koid: 61), target: target)
      XCTAssertEqual(result.outcome, .refused(.badState))
      XCTAssertEqual(
        result.steps,
        [.resolveThreadHandle, .inspectCallingProcessRegistryAndLifecycle])
    }
  }

  func testThreadStartPublishesBeforeExactlyOneSchedulerNotification() {
    let result = assessThreadStartControlWire(
      resolution: .present(koid: 61), target: .startable(threadKoid: 61))
    XCTAssertEqual(result.outcome, .started(threadKoid: 61))
    XCTAssertEqual(
      result.steps,
      [
        .resolveThreadHandle, .inspectCallingProcessRegistryAndLifecycle,
        .publishThreadStart, .notifyScheduler,
      ])
  }
}

extension Array {
  fileprivate func prependedForTest(with element: Element) -> [Element] {
    [element] + self
  }
}
