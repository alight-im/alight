import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class ProcessThreadLifecycleWireEdgeTests: XCTestCase {

  // MARK: - Process.kill / Process.suspend / Process.resume

  private func processControl(
    _ operation: ProcessControlWireOperation,
    resolution: TaskHandleResolutionEvidence = .present(koid: 41),
    lifecycle: ProcessExitStateEvidence = .notExiting
  ) -> ProcessControlWirePlan {
    assessProcessControlWire(operation: operation, resolution: resolution, lifecycle: lifecycle)
  }

  func testProcessControlHandleEvidencePrecedesLifecycle() {
    for operation in [ProcessControlWireOperation.kill, .suspend, .resume] {
      for (resolution, error) in [
        (TaskHandleResolutionEvidence.missing, SyscallErrorCode.invalidHandle),
        (.wrongType, .wrongType),
        (.lackingRights, .accessDenied),
      ] {
        let plan = processControl(operation, resolution: resolution, lifecycle: .exiting)
        XCTAssertEqual(plan.outcome, .refused(error))
        XCTAssertEqual(plan.steps, [.resolveProcessHandle])
      }
    }
  }

  func testProcessKillClaimsExitOnceAndIsIdempotentThereafter() {
    let first = processControl(.kill)
    XCTAssertEqual(first.outcome, .applied(.exitClaimed))
    XCTAssertEqual(
      first.steps, [.resolveProcessHandle, .inspectProcessLifecycle, .publishControlEffect])

    let repeated = processControl(.kill, lifecycle: .exiting)
    XCTAssertEqual(repeated.outcome, .applied(.exitAlreadyClaimed))
    XCTAssertEqual(repeated.steps, [.resolveProcessHandle, .inspectProcessLifecycle])
  }

  func testProcessSuspendAndResumeRequireALiveProcessButAreIdempotentWhileLive() {
    for (operation, effect) in [
      (ProcessControlWireOperation.suspend, ProcessControlWireEffect.suspended),
      (.resume, .resumed),
    ] {
      let live = processControl(operation)
      XCTAssertEqual(live.outcome, .applied(effect))
      XCTAssertEqual(
        live.steps, [.resolveProcessHandle, .inspectProcessLifecycle, .publishControlEffect])

      let exiting = processControl(operation, lifecycle: .exiting)
      XCTAssertEqual(exiting.outcome, .refused(.badState))
      XCTAssertEqual(exiting.steps, [.resolveProcessHandle, .inspectProcessLifecycle])
    }
  }

  // MARK: - Exit calls

  func testProcessExitPreservesEveryBitPatternAsTheFirstClaimant() {
    for word in [UInt64(0), 1, 0x8000_0000_0000_0000, UInt64.max] {
      let plan = assessProcessExitWire(
        codeWord: word, caller: .present, lifecycle: .notExiting)
      XCTAssertEqual(
        plan.outcome, .terminal(.firstClaim(code: Int64(bitPattern: word))))
      XCTAssertEqual(
        plan.steps,
        [.selectCallingProcess, .inspectExitClaim, .publishExitClaim, .stopAdmittedThreads])
    }
  }

  func testProcessExitAfterAnotherClaimantIsTerminalButDoesNotRewriteCause() {
    let plan = assessProcessExitWire(
      codeWord: 77, caller: .present, lifecycle: .exiting)
    XCTAssertEqual(plan.outcome, .terminal(.alreadyTerminating))
    XCTAssertEqual(plan.steps, [.selectCallingProcess, .inspectExitClaim])
  }

  func testProcessExitWithoutACallingProcessIsBadState() {
    let plan = assessProcessExitWire(codeWord: 0, caller: .absent, lifecycle: .notExiting)
    XCTAssertEqual(plan.outcome, .refused(.badState))
    XCTAssertEqual(plan.steps, [.selectCallingProcess])
  }

  func testThreadExitIsTerminalAndPreservesTheExactCodeBits() {
    for word in [UInt64(0), 42, 0xffff_ffff_ffff_fffe] {
      let plan = assessThreadExitWire(codeWord: word)
      XCTAssertEqual(plan.code, Int64(bitPattern: word))
      XCTAssertEqual(plan.steps, [.decodeExitCode, .terminateCallingThread])
    }
  }

  // MARK: - Process.current

  private func processCurrent(
    caller: TaskCallerEvidence = .present,
    lifecycle: ProcessExitStateEvidence = .notExiting,
    gate: JobReturnGateEvidence = .run,
    cached: UInt64? = nil,
    installation: BorrowedCurrentInstallEvidence = .installable(freshName: 0x1234)
  ) -> CurrentProcessWirePlan {
    assessProcessCurrentWire(
      caller: caller, lifecycle: lifecycle, returnGate: gate, cachedName: cached,
      installation: installation)
  }

  func testCurrentHandleBorrowedFactsSeparateLifetimeFromPermanence() {
    XCTAssertFalse(processCurrentBorrowedHandleFacts.countsInObjectHandleLifetime)
    XCTAssertFalse(processCurrentBorrowedHandleFacts.transferable)
    XCTAssertFalse(processCurrentBorrowedHandleFacts.permanent)
    XCTAssertTrue(processCurrentBorrowedHandleFacts.closeableLocally)

    XCTAssertFalse(threadCurrentBorrowedHandleFacts.countsInObjectHandleLifetime)
    XCTAssertFalse(threadCurrentBorrowedHandleFacts.transferable)
    XCTAssertTrue(threadCurrentBorrowedHandleFacts.permanent)
    XCTAssertFalse(threadCurrentBorrowedHandleFacts.closeableLocally)
  }

  func testProcessCurrentRequiresLiveCallerProcessAndNonterminalGate() {
    let absent = processCurrent(caller: .absent)
    XCTAssertEqual(absent.outcome, .refused(.badState))
    XCTAssertEqual(absent.steps, [.selectCallingProcess])

    for gate in [JobReturnGateEvidence.run, .frozen] {
      let plan = processCurrent(gate: gate)
      XCTAssertEqual(plan.outcome, .installed(name: 0x1234, reusedCachedName: false))
    }

    for (lifecycle, gate) in [
      (ProcessExitStateEvidence.exiting, JobReturnGateEvidence.run),
      (.notExiting, .terminate),
    ] {
      let plan = processCurrent(lifecycle: lifecycle, gate: gate, cached: 99)
      XCTAssertEqual(plan.outcome, .refused(.badState))
      XCTAssertEqual(plan.steps, [.selectCallingProcess, .inspectProcessAndReturnGate])
    }
  }

  func testProcessCurrentReusesLiveCachedGenerationBeforeCapacityEvidence() {
    let plan = processCurrent(cached: 0xfeed, installation: .tableFull)
    XCTAssertEqual(plan.outcome, .installed(name: 0xfeed, reusedCachedName: true))
    XCTAssertEqual(
      plan.steps,
      [.selectCallingProcess, .inspectProcessAndReturnGate, .reuseCachedBorrowedName])
  }

  func testProcessCurrentInstallationEvidenceIsOrderedExactly() {
    let rights = processCurrent(installation: .rightsExceedObjectMaximum)
    XCTAssertEqual(rights.outcome, .refused(.accessDenied))
    XCTAssertEqual(
      rights.steps,
      [
        .selectCallingProcess, .inspectProcessAndReturnGate, .reuseCachedBorrowedName,
        .validateFixedRights,
      ])

    let full = processCurrent(installation: .tableFull)
    XCTAssertEqual(full.outcome, .refused(.tooManyHandles))
    XCTAssertEqual(
      full.steps,
      [
        .selectCallingProcess, .inspectProcessAndReturnGate, .reuseCachedBorrowedName,
        .validateFixedRights, .measureTightenedTableCapacity,
      ])

    let dead = processCurrent(installation: .objectNotLive)
    XCTAssertEqual(dead.outcome, .refused(.badState))
    XCTAssertEqual(
      dead.steps,
      [
        .selectCallingProcess, .inspectProcessAndReturnGate, .reuseCachedBorrowedName,
        .validateFixedRights, .measureTightenedTableCapacity, .pinProcessObject,
      ])

    let installed = processCurrent(installation: .installable(freshName: 0x555))
    XCTAssertEqual(installed.outcome, .installed(name: 0x555, reusedCachedName: false))
    XCTAssertEqual(
      installed.steps,
      [
        .selectCallingProcess, .inspectProcessAndReturnGate, .reuseCachedBorrowedName,
        .validateFixedRights, .measureTightenedTableCapacity, .pinProcessObject,
        .publishBorrowedName,
      ])
  }

  // MARK: - Thread.current

  private func threadCurrent(
    caller: TaskCallerEvidence = .present,
    lifecycle: ProcessExitStateEvidence = .notExiting,
    gate: JobReturnGateEvidence = .run,
    thread: CurrentThreadRegistrationEvidence = .admittedUnterminated,
    cached: UInt64? = nil,
    installation: BorrowedCurrentInstallEvidence = .installable(freshName: 0x2345)
  ) -> CurrentThreadWirePlan {
    assessThreadCurrentWire(
      caller: caller, lifecycle: lifecycle, returnGate: gate, thread: thread,
      cachedName: cached, installation: installation)
  }

  func testThreadCurrentRequiresAdmittedUnterminatedThread() {
    let missing = threadCurrent(thread: .missingOrTerminated, cached: 0xaa)
    XCTAssertEqual(missing.outcome, .refused(.badState))
    XCTAssertEqual(
      missing.steps, [.selectCallingProcessAndThread, .inspectProcessThreadAndReturnGate])

    let live = threadCurrent(thread: .admittedUnterminated)
    XCTAssertEqual(live.outcome, .installed(name: 0x2345, reusedCachedName: false))
  }

  func testThreadCurrentReusesPermanentNameAndInstallsItAsBorrowed() {
    let cached = threadCurrent(cached: 0xaa, installation: .objectNotLive)
    XCTAssertEqual(cached.outcome, .installed(name: 0xaa, reusedCachedName: true))
    XCTAssertEqual(cached.facts, threadCurrentBorrowedHandleFacts)

    let installed = threadCurrent(installation: .installable(freshName: 0xbb))
    XCTAssertEqual(installed.outcome, .installed(name: 0xbb, reusedCachedName: false))
    XCTAssertEqual(installed.facts, threadCurrentBorrowedHandleFacts)
    XCTAssertEqual(installed.steps.last, .publishBorrowedName)
  }

  // MARK: - Thread.id

  func testThreadIdReadsOnlyThePinnedObjectKoidAfterResolution() {
    let plan = assessThreadIdWire(resolution: .present(koid: 0x1122_3344))
    XCTAssertEqual(plan.outcome, .identifier(0x1122_3344))
    XCTAssertEqual(plan.steps, [.resolveThreadHandle, .readObjectKoid])
  }

  func testThreadIdResolutionFailures() {
    for (resolution, error) in [
      (ThreadIdHandleEvidence.missing, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
    ] {
      let plan = assessThreadIdWire(resolution: resolution)
      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertEqual(plan.steps, [.resolveThreadHandle])
    }
  }

  // MARK: - Thread.kill

  private func threadKill(
    resolution: TaskHandleResolutionEvidence = .present(koid: 9),
    processExiting: Bool = false,
    registry: ThreadRegistryEvidence = .admitted(phase: .started, stopRequested: false)
  ) -> ThreadKillWirePlan {
    assessThreadKillWire(
      resolution: resolution, processExiting: processExiting, registry: registry)
  }

  func testThreadKillPublishesStopBeforeSchedulerNotification() {
    let plan = threadKill()
    XCTAssertEqual(plan.outcome, .stopPublished)
    XCTAssertEqual(
      plan.steps,
      [
        .resolveOwnThreadHandle, .inspectProcessAndThreadState,
        .publishStopRequest, .notifySchedulerStop,
      ])
  }

  func testThreadKillBadStateLattice() {
    for registry in [
      ThreadRegistryEvidence.absent,
      .admitted(phase: .created, stopRequested: false),
      .admitted(phase: .started, stopRequested: true),
    ] {
      let plan = threadKill(registry: registry)
      XCTAssertEqual(plan.outcome, .refused(.badState))
      XCTAssertEqual(plan.steps, [.resolveOwnThreadHandle, .inspectProcessAndThreadState])
    }

    let exiting = threadKill(
      processExiting: true,
      registry: .admitted(phase: .started, stopRequested: false))
    XCTAssertEqual(exiting.outcome, .refused(.badState))
  }

  func testThreadKillHandleEvidencePrecedesState() {
    for (resolution, error) in [
      (TaskHandleResolutionEvidence.missing, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.lackingRights, .accessDenied),
    ] {
      let plan = threadKill(resolution: resolution, registry: .absent)
      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertEqual(plan.steps, [.resolveOwnThreadHandle])
    }
  }

  // MARK: - Thread.setQos / Thread.setRealtime

  private func qosPlan(
    word: UInt64 = 2,
    resolution: TaskHandleResolutionEvidence = .present(koid: 9),
    processExiting: Bool = false,
    registry: ThreadRegistryEvidence = .admitted(phase: .created, stopRequested: false),
    jobPolicyAvailable: Bool = true,
    ceiling: UInt8 = 5,
    entitled: Bool = true,
    scheduler: ThreadSchedulerApplyEvidence = .ok
  ) -> ThreadPolicyWirePlan {
    assessThreadSetQosWirePlan(
      qosWord: word, resolution: resolution, processExiting: processExiting,
      registry: registry, jobPolicyAvailable: jobPolicyAvailable,
      jobQosCeiling: ceiling, realtimeEntitled: entitled, scheduler: scheduler)
  }

  func testThreadQosScalarMalformedInputPrecedesHandleResolution() {
    for word in [UInt64(6), UInt64(1) << 32] {
      let plan = qosPlan(
        word: word, resolution: .missing, jobPolicyAvailable: false, ceiling: 0,
        entitled: false, scheduler: .unsupported)
      XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
      XCTAssertEqual(plan.steps, [.validateScalarShape])
    }
  }

  func testThreadPolicyHandleAndLifecycleOrder() {
    for (resolution, error) in [
      (TaskHandleResolutionEvidence.missing, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.lackingRights, .accessDenied),
    ] {
      let plan = qosPlan(resolution: resolution)
      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertEqual(plan.steps, [.validateScalarShape, .resolveOwnThreadHandle])
    }

    for registry in [
      ThreadRegistryEvidence.absent,
      .admitted(phase: .created, stopRequested: true),
      .admitted(phase: .started, stopRequested: true),
    ] {
      let plan = qosPlan(registry: registry)
      XCTAssertEqual(plan.outcome, .refused(.badState))
      XCTAssertEqual(
        plan.steps,
        [.validateScalarShape, .resolveOwnThreadHandle, .inspectThreadAndJobState])
    }

    let exiting = qosPlan(processExiting: true)
    XCTAssertEqual(exiting.outcome, .refused(.badState))

    let noPolicy = qosPlan(jobPolicyAvailable: false)
    XCTAssertEqual(noPolicy.outcome, .refused(.badState))
  }

  func testCreatedThreadMayReceivePolicyBeforeStart() {
    let plan = qosPlan(registry: .admitted(phase: .created, stopRequested: false))
    XCTAssertEqual(plan.outcome, .applied(.setQos(2)))
    XCTAssertEqual(
      plan.steps,
      [
        .validateScalarShape, .resolveOwnThreadHandle, .inspectThreadAndJobState,
        .checkJobQosCeiling, .applySchedulerPolicy, .recordRequestedQos,
      ])
  }

  func testQosCeilingPrecedesRealtimeEntitlementAndScheduler() {
    let plan = qosPlan(word: 5, ceiling: 4, entitled: false, scheduler: .unsupported)
    XCTAssertEqual(plan.outcome, .refused(.accessDenied))
    XCTAssertEqual(
      plan.steps,
      [
        .validateScalarShape, .resolveOwnThreadHandle, .inspectThreadAndJobState,
        .checkJobQosCeiling,
      ])
  }

  func testRealtimeEntitlementIsConsultedOnlyForClassFive() {
    let lower = qosPlan(word: 4, ceiling: 5, entitled: false)
    XCTAssertEqual(lower.outcome, .applied(.setQos(4)))
    XCTAssertFalse(lower.steps.contains(.checkRealtimeEntitlement))

    let realtime = qosPlan(word: 5, ceiling: 5, entitled: false)
    XCTAssertEqual(realtime.outcome, .refused(.notEntitled))
    XCTAssertEqual(
      realtime.steps,
      [
        .validateScalarShape, .resolveOwnThreadHandle, .inspectThreadAndJobState,
        .checkJobQosCeiling, .checkRealtimeEntitlement,
      ])
  }

  func testSchedulerAnswerIsLastAndOnlySuccessRecordsRequestedQos() {
    for (evidence, error) in [
      (ThreadSchedulerApplyEvidence.denied, SyscallErrorCode.accessDenied),
      (.notEntitled, .notEntitled),
      (.badState, .badState),
      (.unsupported, .unsupported),
    ] {
      let plan = qosPlan(scheduler: evidence)
      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertFalse(plan.steps.contains(.recordRequestedQos))
    }
  }

  private func realtimePlan(
    period: UInt64 = 100,
    computation: UInt64 = 10,
    constraint: UInt64 = 20,
    resolution: TaskHandleResolutionEvidence = .present(koid: 9),
    processExiting: Bool = false,
    registry: ThreadRegistryEvidence = .admitted(phase: .started, stopRequested: false),
    jobPolicyAvailable: Bool = true,
    ceiling: UInt8 = 5,
    entitled: Bool = true,
    scheduler: ThreadSchedulerApplyEvidence = .ok
  ) -> ThreadPolicyWirePlan {
    assessThreadSetRealtimeWirePlan(
      period: period, computation: computation, constraint: constraint,
      resolution: resolution, processExiting: processExiting, registry: registry,
      jobPolicyAvailable: jobPolicyAvailable, jobQosCeiling: ceiling,
      realtimeEntitled: entitled, scheduler: scheduler)
  }

  func testRealtimeScalarLattice() {
    for arguments in [
      (period: UInt64(0), computation: UInt64(0), constraint: UInt64(0)),
      (period: UInt64(100), computation: UInt64(30), constraint: UInt64(20)),
      (period: UInt64(100), computation: UInt64(90), constraint: UInt64(101)),
    ] {
      let plan = realtimePlan(
        period: arguments.period, computation: arguments.computation,
        constraint: arguments.constraint, resolution: .missing)
      XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
      XCTAssertEqual(plan.steps, [.validateScalarShape])
    }
  }

  func testZeroComputationIsWireInputAndRealtimeUsesClassFiveEvidence() {
    let plan = realtimePlan(period: 100, computation: 0, constraint: 0)
    XCTAssertEqual(
      plan.outcome,
      .applied(.setRealtime(period: 100, computation: 0, constraint: 0)))
    XCTAssertTrue(plan.steps.contains(.checkRealtimeEntitlement))

    let denied = realtimePlan(entitled: false)
    XCTAssertEqual(denied.outcome, .refused(.notEntitled))
  }

  func testRealtimeCeilingAndSchedulerFollowLifecycle() {
    let ceiling = realtimePlan(ceiling: 4, entitled: false, scheduler: .unsupported)
    XCTAssertEqual(ceiling.outcome, .refused(.accessDenied))

    let unsupported = realtimePlan(scheduler: .unsupported)
    XCTAssertEqual(unsupported.outcome, .refused(.unsupported))
    XCTAssertEqual(unsupported.steps.last, .applySchedulerPolicy)
  }

  // MARK: - TLS base

  func testThreadSetTlsBaseAcceptsZeroAndInsideUserRangeOnly() {
    let userRange: Range<UInt64> = 0x1000..<0x2000
    XCTAssertEqual(assessThreadSetTlsBaseWire(base: 0, userRange: userRange), .accepted(0))
    XCTAssertEqual(assessThreadSetTlsBaseWire(base: 0x1000, userRange: userRange), .accepted(0x1000))
    XCTAssertEqual(assessThreadSetTlsBaseWire(base: 0x1fff, userRange: userRange), .accepted(0x1fff))

    for base in [UInt64(1), 0x0fff, 0x2000, UInt64.max] {
      XCTAssertEqual(
        assessThreadSetTlsBaseWire(base: base, userRange: userRange),
        .refused(.invalidArgument))
    }
  }

  func testThreadTlsBaseReadReturnsRawStoredBits() {
    for value in [UInt64(0), 0x1000, 0xffff_ffff_ffff_ffff] {
      XCTAssertEqual(assessThreadTlsBaseReadWire(storedBase: value), value)
    }
  }
}
