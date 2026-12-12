import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class ProcessCreationControlWireEdgeTests: XCTestCase {
  private let options = ProcessCreateOptionsFacts(
    executable: 0x101, bootstrap: 0x202, appID: 0x303, team: 0x404,
    entitlements: 0x5f, stackSize: 1 << 21, signingSource: 3, flags: 2,
    reserved: 0)

  private func evidence() -> ProcessCreationControlEvidence {
    ProcessCreationControlEvidence(
      admissionLaunch: .present(koid: 11),
      admissionJob: .present(koid: 21),
      operand: .valid(options),
      publicationLaunch: .present(koid: 11),
      publicationJob: .present(koid: 21),
      bootstrap: .present(koid: 31),
      threadSpaceBound: true,
      executable: .present(koid: 41),
      image: .ready(
        executableEntitlements: 0x53,
        systemCallRange: 0x40_0000..<0x41_0000),
      processMint: .minted(processKoid: 51),
      threadMint: .minted(threadKoid: 61),
      threadPreparation: .ready,
      threadAdmission: .added,
      childBootstrapInstallation: .installed,
      callerProcessInstallation: .installed(name: 0x1234),
      bootstrapTake: .taken,
      callerRollbackJoinCancellation: .canceled,
      jobMaximumQos: 1)
  }

  private func plan(
    mutate: (inout ProcessCreationControlEvidence) -> Void = { _ in }
  ) -> ProcessCreationControlWirePlan {
    var input = evidence()
    mutate(&input)
    return assessProcessCreationControlWire(evidence: input)
  }

  private let successSteps: [ProcessCreationControlWireStep] = [
    .proveLaunchAtAdmission, .proveJobAtAdmission, .validateAndCopyOptions,
    .reproveLaunch, .republishJobHandle, .resolveBootstrapChannel,
    .inspectThreadSpace, .resolveExecutableNode, .prepareProcessImage,
    .mintProcessObject, .mintMainThread, .prepareMainThread,
    .publishProcessIdentity, .admitMainThread, .installBootstrapInChild,
    .installProcessHandleInCaller, .takeBootstrapFromCaller,
  ]

  func testCreationSuccessPublishesExactIdentityEntitlementsRangeQosAndOrder() {
    let result = plan()
    XCTAssertEqual(result.steps, successSteps)
    guard case .created(let success) = result.outcome else {
      XCTFail("valid creation evidence was refused: \(result.outcome)")
      return
    }
    XCTAssertEqual(success.handle, 0x1234)
    XCTAssertEqual(success.processKoid, 51)
    XCTAssertEqual(success.mainThreadKoid, 61)
    XCTAssertEqual(
      success.identity,
      ProcessCreationIdentityWireFacts(
        appID: 0x303, team: 0x404, signingSource: 3,
        developerMode: false, isMain: true))
    XCTAssertEqual(success.admittedEntitlements, 0x53)
    XCTAssertEqual(success.systemCallRange, 0x40_0000..<0x41_0000)
    XCTAssertEqual(success.initialQos, 1)
  }

  func testCreationDefaultQosIsTwoWhenPolicyEvidenceDoesNotLowerIt() {
    let ceilings: [UInt8?] = [nil, 2, 5]
    for ceiling in ceilings {
      let result = plan { $0.jobMaximumQos = ceiling }
      guard case .created(let success) = result.outcome else {
        XCTFail("valid creation evidence was refused: \(result.outcome)")
        return
      }
      XCTAssertEqual(success.initialQos, 2)
    }
    let lowered = plan { $0.jobMaximumQos = 0 }
    guard case .created(let success) = lowered.outcome else {
      XCTFail("valid creation evidence was refused: \(lowered.outcome)")
      return
    }
    XCTAssertEqual(success.initialQos, 0)
  }

  func testLaunchAndJobAdmissionPrecedeOptionsUserCopy() {
    let launchFirst = plan {
      $0.operand = .refused(.optionsCopyFailed)
      $0.admissionLaunch = .lackingRights
    }
    XCTAssertEqual(launchFirst.outcome, .refused(.accessDenied))
    XCTAssertEqual(launchFirst.steps, [.proveLaunchAtAdmission])

    let jobSecond = plan {
      $0.operand = .refused(.optionsCopyFailed)
      $0.admissionJob = .lackingRights
    }
    XCTAssertEqual(jobSecond.outcome, .refused(.accessDenied))
    XCTAssertEqual(jobSecond.steps, [.proveLaunchAtAdmission, .proveJobAtAdmission])

    for (resolution, error) in [
      (TaskHandleResolutionEvidence.missing, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.lackingRights, .accessDenied),
    ] {
      let launch = plan {
        $0.admissionLaunch = resolution
        $0.operand = .refused(.optionsCopyFailed)
      }
      XCTAssertEqual(launch.outcome, .refused(error))
      XCTAssertEqual(launch.steps, [.proveLaunchAtAdmission])
    }
  }

  func testMalformedOptionsStopBeforeAnyCapabilityRepublication() {
    let result = plan {
      $0.operand = .refused(.nonzeroReserved(1))
      $0.publicationLaunch = .missing
    }
    XCTAssertEqual(result.outcome, .refused(.invalidArgument))
    XCTAssertEqual(
      result.steps,
      [.proveLaunchAtAdmission, .proveJobAtAdmission, .validateAndCopyOptions])
  }

  func testCapabilityRepublicationPrecedesBootstrapThreadAndExecutableEvidence() {
    for (resolution, error) in [
      (TaskHandleResolutionEvidence.missing, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.lackingRights, .accessDenied),
    ] {
      let launch = plan {
        $0.publicationLaunch = resolution
        $0.bootstrap = .missing
        $0.threadSpaceBound = false
      }
      XCTAssertEqual(launch.outcome, .refused(error))
      XCTAssertEqual(
        launch.steps,
        [
          .proveLaunchAtAdmission, .proveJobAtAdmission, .validateAndCopyOptions,
          .reproveLaunch,
        ])

      let job = plan {
        $0.publicationJob = resolution
        $0.bootstrap = .missing
        $0.threadSpaceBound = false
      }
      XCTAssertEqual(job.outcome, .refused(error))
      XCTAssertEqual(
        job.steps,
        [
          .proveLaunchAtAdmission, .proveJobAtAdmission, .validateAndCopyOptions,
          .reproveLaunch, .republishJobHandle,
        ])
    }
  }

  func testBootstrapThenThreadSpaceThenExecutableAreTheUseOrder() {
    let bootstrap = plan {
      $0.bootstrap = .wrongType
      $0.threadSpaceBound = false
      $0.executable = .missing
    }
    XCTAssertEqual(bootstrap.outcome, .refused(.wrongType))
    XCTAssertEqual(
      bootstrap.steps,
      [
        .proveLaunchAtAdmission, .proveJobAtAdmission, .validateAndCopyOptions,
        .reproveLaunch, .republishJobHandle, .resolveBootstrapChannel,
      ])

    let unbound = plan {
      $0.threadSpaceBound = false
      $0.executable = .missing
      $0.image = .outOfMemory
    }
    XCTAssertEqual(unbound.outcome, .refused(.outOfMemory))
    XCTAssertEqual(
      unbound.steps,
      [
        .proveLaunchAtAdmission, .proveJobAtAdmission, .validateAndCopyOptions,
        .reproveLaunch, .republishJobHandle, .resolveBootstrapChannel,
        .inspectThreadSpace,
      ])

    let executable = plan {
      $0.executable = .lackingRights
      $0.image = .outOfMemory
    }
    XCTAssertEqual(executable.outcome, .refused(.accessDenied))
    XCTAssertEqual(
      executable.steps,
      [
        .proveLaunchAtAdmission, .proveJobAtAdmission, .validateAndCopyOptions,
        .reproveLaunch, .republishJobHandle, .resolveBootstrapChannel,
        .inspectThreadSpace, .resolveExecutableNode,
      ])
  }

  func testImagePreparationRefusalsHaveNoImageRollbackBecauseNoneWasMade() {
    for (image, error) in [
      (ProcessImagePreparationEvidence.invalidArgument, SyscallErrorCode.invalidArgument),
      (.notFound, .notFound),
      (.accessDenied, .accessDenied),
      (.outOfMemory, .outOfMemory),
    ] {
      let result = plan { $0.image = image }
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertTrue(result.steps.contains(.prepareProcessImage))
      XCTAssertFalse(result.steps.contains(.discardProcessImage))
      XCTAssertFalse(result.steps.contains(.mintProcessObject))
    }
  }

  func testProcessMintFailureDiscardsThePreparedImageBeforeReturning() {
    for (mint, error) in [
      (ProcessObjectMintEvidence.poolExhausted, SyscallErrorCode.outOfMemory),
      (.jobRefused, .quotaExceeded),
    ] {
      let result = plan { $0.processMint = mint }
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertEqual(
        Array(result.steps.suffix(2)), [.mintProcessObject, .discardProcessImage])
      XCTAssertTrue(result.steps.contains(.discardProcessImage))
      XCTAssertFalse(result.steps.contains(.mintMainThread))
      XCTAssertFalse(result.steps.contains(.terminateChildProcess))
    }
  }

  func testMainThreadMintFailureTerminatesTheAlreadyMadeChild() {
    for (mint, error) in [
      (ProcessMainThreadMintEvidence.ownerTerminated, SyscallErrorCode.badState),
      (.unavailable, .outOfMemory),
    ] {
      let result = plan { $0.threadMint = mint }
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertEqual(
        Array(result.steps.suffix(2)), [.mintMainThread, .terminateChildProcess])
      XCTAssertFalse(result.steps.contains(.discardProcessImage))
    }
  }

  func testMainThreadPreparationFailureUnmintsBeforeChildTermination() {
    for (preparation, error) in [
      (ProcessMainThreadPreparationEvidence.invalidArgument, SyscallErrorCode.invalidArgument),
      (.outOfMemory, .outOfMemory),
    ] {
      let result = plan { $0.threadPreparation = preparation }
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertEqual(
        Array(result.steps.suffix(3)),
        [.prepareMainThread, .unmintMainThread, .terminateChildProcess])
      XCTAssertFalse(result.steps.contains(.publishProcessIdentity))
    }
  }

  func testThreadAdmissionFailureDiscardsPreparedThreadWithoutCancelJoin() {
    for (admission, error) in [
      (ProcessMainThreadAdmissionEvidence.quota, SyscallErrorCode.quotaExceeded),
      (.noSpace, .outOfMemory),
      (.invalid, .badState),
      (.denied, .badState),
    ] {
      let result = plan { $0.threadAdmission = admission }
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertEqual(
        Array(result.steps.suffix(4)),
        [
          .publishProcessIdentity, .admitMainThread, .discardMainThread,
          .terminateChildProcess,
        ])
      XCTAssertFalse(result.steps.contains(.cancelMainThreadJoin))
    }
  }

  func testChildBootstrapInstallationFailureCancelsJoinBeforeTermination() {
    let result = plan { $0.childBootstrapInstallation = .refused }
    XCTAssertEqual(result.outcome, .refused(.quotaExceeded))
    XCTAssertEqual(
      Array(result.steps.suffix(4)),
      [
        .installBootstrapInChild, .cancelMainThreadJoin, .discardMainThread,
        .terminateChildProcess,
      ])
    XCTAssertFalse(result.steps.contains(.installProcessHandleInCaller))
  }

  func testCallerHandleFullCancelsJoinAndTerminatesWithoutClosingAHandleItNeverInstalled() {
    let result = plan { $0.callerProcessInstallation = .refused }
    XCTAssertEqual(result.outcome, .refused(.quotaExceeded))
    XCTAssertEqual(
      Array(result.steps.suffix(4)),
      [
        .installProcessHandleInCaller, .cancelMainThreadJoin, .discardMainThread,
        .terminateChildProcess,
      ])
    XCTAssertFalse(result.steps.contains(.closeInstalledProcessHandle))
    XCTAssertFalse(result.steps.contains(.takeBootstrapFromCaller))
  }

  func testLosingBootstrapAtCommitClosesInstalledProcessBeforeUnwindingThreadAdmission() {
    let result = plan { $0.bootstrapTake = .lost }
    XCTAssertEqual(result.outcome, .refused(.invalidHandle))
    XCTAssertEqual(
      Array(result.steps.suffix(5)),
      [
        .takeBootstrapFromCaller, .closeInstalledProcessHandle,
        .cancelMainThreadJoin, .discardMainThread, .terminateChildProcess,
      ])
  }

  func testConcurrentCallerCommitRollbackDoesNotDuplicateMachineDiscard() {
    let installation = plan {
      $0.callerProcessInstallation = .refused
      $0.callerRollbackJoinCancellation = .alreadyCanceledOrTerminated
    }
    XCTAssertEqual(installation.outcome, .refused(.quotaExceeded))
    XCTAssertTrue(installation.steps.contains(.cancelMainThreadJoin))
    XCTAssertFalse(installation.steps.contains(.discardMainThread))
    XCTAssertTrue(installation.steps.contains(.terminateChildProcess))

    let bootstrap = plan {
      $0.bootstrapTake = .lost
      $0.callerRollbackJoinCancellation = .alreadyCanceledOrTerminated
    }
    XCTAssertEqual(bootstrap.outcome, .refused(.invalidHandle))
    XCTAssertEqual(
      Array(bootstrap.steps.suffix(4)),
      [
        .takeBootstrapFromCaller, .closeInstalledProcessHandle,
        .cancelMainThreadJoin, .terminateChildProcess,
      ])
  }

  // MARK: - Process.start

  func testStartHandleEvidencePrecedesProcessRegistryEvidence() {
    for (resolution, error) in [
      (TaskHandleResolutionEvidence.missing, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.lackingRights, .accessDenied),
    ] {
      let result = assessProcessStartControlWire(
        resolution: resolution, target: .foreignObject)
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertEqual(result.steps, [.resolveProcessHandle])
    }
  }

  func testStartForeignAndRegisteredNonstartableTargetsKeepTheirDistinctErrors() {
    for (target, error) in [
      (ProcessStartTargetEvidence.foreignObject, SyscallErrorCode.wrongType),
      (.missingMainThread, .badState),
      (.alreadyStartedOrLifecycleChanged, .badState),
      (.returnGateTerminated, .badState),
    ] {
      let result = assessProcessStartControlWire(
        resolution: .present(koid: 51), target: target)
      XCTAssertEqual(result.outcome, .refused(error))
      XCTAssertEqual(
        result.steps, [.resolveProcessHandle, .inspectProcessRegistrationAndLifecycle])
    }
  }

  func testStartPublishesBeforeExactlyOneSchedulerNotification() {
    let result = assessProcessStartControlWire(
      resolution: .present(koid: 51), target: .startable(mainThreadKoid: 61))
    XCTAssertEqual(result.outcome, .started(mainThreadKoid: 61))
    XCTAssertEqual(
      result.steps,
      [
        .resolveProcessHandle, .inspectProcessRegistrationAndLifecycle,
        .publishMainThreadStart, .notifyScheduler,
      ])
  }
}
