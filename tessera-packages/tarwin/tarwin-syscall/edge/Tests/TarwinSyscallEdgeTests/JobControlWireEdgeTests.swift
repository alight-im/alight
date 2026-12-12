import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class JobControlWireEdgeTests: XCTestCase {
  private let liveJob = JobControlTreeEvidence.live(
    ownFrozen: false, ownKilled: false, ancestorFrozen: false, ancestorKilled: false)

  private func stateControl(
    _ operation: JobStateControlWireOperation,
    resolution: JobHandleResolutionEvidence = .present(koid: 71),
    tree: JobControlTreeEvidence? = nil
  ) -> JobStateControlWirePlan {
    assessJobStateControlWire(
      operation: operation, resolution: resolution, tree: tree ?? liveJob)
  }

  // MARK: - State-control handle and tree ordering

  func testStateControlHandleEvidencePrecedesTreeEvidence() {
    for operation in [JobStateControlWireOperation.kill, .freeze, .thaw] {
      for (resolution, error) in [
        (JobHandleResolutionEvidence.missing, SyscallErrorCode.invalidHandle),
        (.wrongType, .wrongType),
        (.lackingRights, .accessDenied),
      ] {
        let plan = stateControl(operation, resolution: resolution, tree: .unreachable)
        XCTAssertEqual(plan.outcome, .refused(error))
        XCTAssertEqual(plan.steps, [.resolveJobHandle])
      }
    }
  }

  func testStateControlStaleTreeEvidenceIsBadStateAfterCapability() {
    for operation in [JobStateControlWireOperation.kill, .freeze, .thaw] {
      let plan = stateControl(operation, tree: .unreachable)
      XCTAssertEqual(plan.outcome, .refused(.badState))
      XCTAssertEqual(plan.steps, [.resolveJobHandle, .inspectJobTreeState])
    }
  }

  func testJobKillFirstTransitionKicksMembersThenPublishesTerminationEvidence() {
    let plan = stateControl(.kill)
    XCTAssertEqual(
      plan.outcome,
      .applied(
        JobStateControlWireEffect(
          transition: .changed, kicksMemberProcesses: true,
          scansTerminationPublications: true)))
    XCTAssertEqual(
      plan.steps,
      [
        .resolveJobHandle, .inspectJobTreeState, .publishStateTransition,
        .visitMemberProcesses, .publishTerminationTransitions,
      ])
  }

  func testJobKillUnderKilledAncestorIsLatentButStillPerformsTerminationScan() {
    let plan = stateControl(
      .kill,
      tree: .live(ownFrozen: false, ownKilled: false, ancestorFrozen: false, ancestorKilled: true))
    XCTAssertEqual(
      plan.outcome,
      .applied(
        JobStateControlWireEffect(
          transition: .latent, kicksMemberProcesses: false,
          scansTerminationPublications: true)))
    XCTAssertEqual(
      plan.steps,
      [
        .resolveJobHandle, .inspectJobTreeState, .publishStateTransition,
        .publishTerminationTransitions,
      ])
  }

  func testRepeatedJobKillIsSuccessfulWithoutMemberOrTerminationWaves() {
    for ancestorKilled in [false, true] {
      let plan = stateControl(
        .kill,
        tree: .live(
          ownFrozen: false, ownKilled: true,
          ancestorFrozen: false, ancestorKilled: ancestorKilled))
      XCTAssertEqual(
        plan.outcome,
        .applied(
          JobStateControlWireEffect(
            transition: .unchanged, kicksMemberProcesses: false,
            scansTerminationPublications: false)))
      XCTAssertEqual(plan.steps, [.resolveJobHandle, .inspectJobTreeState])
    }
  }

  func testFreezeAndThawRefuseKilledSubtreeBeforeIdempotence() {
    for operation in [JobStateControlWireOperation.freeze, .thaw] {
      for tree in [
        JobControlTreeEvidence.live(
          ownFrozen: operation == .freeze, ownKilled: true,
          ancestorFrozen: false, ancestorKilled: false),
        .live(
          ownFrozen: operation == .freeze, ownKilled: false,
          ancestorFrozen: false, ancestorKilled: true),
      ] {
        let plan = stateControl(operation, tree: tree)
        XCTAssertEqual(plan.outcome, .refused(.badState))
        XCTAssertEqual(plan.steps, [.resolveJobHandle, .inspectJobTreeState])
      }
    }
  }

  func testFreezeAndThawAreSuccessfulRestatementsWithoutAnotherMemberWalk() {
    for (operation, frozen) in [
      (JobStateControlWireOperation.freeze, true),
      (.thaw, false),
    ] {
      let plan = stateControl(
        operation,
        tree: .live(
          ownFrozen: frozen, ownKilled: false, ancestorFrozen: false, ancestorKilled: false))
      XCTAssertEqual(
        plan.outcome,
        .applied(
          JobStateControlWireEffect(
            transition: .unchanged, kicksMemberProcesses: false,
            scansTerminationPublications: false)))
      XCTAssertEqual(plan.steps, [.resolveJobHandle, .inspectJobTreeState])
    }
  }

  func testFreezeAndThawUnderFrozenAncestorStoreLatentBitWithoutKicks() {
    for operation in [JobStateControlWireOperation.freeze, .thaw] {
      let ownFrozen = operation == .thaw
      let plan = stateControl(
        operation,
        tree: .live(
          ownFrozen: ownFrozen, ownKilled: false, ancestorFrozen: true, ancestorKilled: false))
      XCTAssertEqual(
        plan.outcome,
        .applied(
          JobStateControlWireEffect(
            transition: .latent, kicksMemberProcesses: false,
            scansTerminationPublications: false)))
      XCTAssertEqual(
        plan.steps, [.resolveJobHandle, .inspectJobTreeState, .publishStateTransition])
    }
  }

  func testEffectiveFreezeAndThawTransitionsVisitMembers() {
    for (operation, ownFrozen) in [
      (JobStateControlWireOperation.freeze, false),
      (.thaw, true),
    ] {
      let plan = stateControl(
        operation,
        tree: .live(
          ownFrozen: ownFrozen, ownKilled: false, ancestorFrozen: false, ancestorKilled: false))
      XCTAssertEqual(
        plan.outcome,
        .applied(
          JobStateControlWireEffect(
            transition: .changed, kicksMemberProcesses: true,
            scansTerminationPublications: false)))
      XCTAssertEqual(
        plan.steps,
        [
          .resolveJobHandle, .inspectJobTreeState, .publishStateTransition,
          .visitMemberProcesses,
        ])
    }
  }

  // MARK: - Policy normalization

  private func requestedPolicy(
    processes: UInt32 = 2, threads: UInt32 = 4, handles: UInt32 = 16,
    memory: UInt64 = 1 << 20, cpu: UInt32 = 40, qos: UInt32 = 2, flags: UInt32 = 1
  ) -> JobPolicyFacts {
    JobPolicyFacts(
      maxProcesses: processes, maxThreads: threads, maxHandlesPerProcess: handles,
      memoryLimit: memory, cpuShare: cpu, maxQos: qos, flags: flags)
  }

  private let ceiling = JobPolicyCeilingFacts(
    maxProcesses: 8, maxThreads: 32, maxHandlesPerProcess: 128,
    memoryLimit: 8 << 20, cpuShare: 80, maxQos: 4)

  private func inherited(
    realtime: UInt64? = 300_000_000, denials: UInt32 = 2
  ) -> JobPolicyInheritedWireFacts {
    JobPolicyInheritedWireFacts(
      realtimeLimitPpb: realtime, jetsamBand: 3, ioRank: 2,
      entitlements: 0x55, denials: denials, killOnClose: true)
  }

  func testCreationPolicyResolvesDefaultWidthsInheritanceAndDenialUnion() {
    let application = normalizeJobControlPolicy(
      requestedPolicy(threads: 0, handles: 0, memory: 0, cpu: 0),
      ceiling: ceiling, inherited: inherited(), creating: true)
    XCTAssertEqual(application.maxThreads, jobControlDefaultThreadsPerProcess)
    XCTAssertEqual(application.maxHandlesPerProcess, jobControlDefaultHandlesPerProcess)
    XCTAssertEqual(application.memoryLimit, ceiling.memoryLimit)
    XCTAssertEqual(application.cpuShare, ceiling.cpuShare)
    XCTAssertEqual(application.maxQos, 2)
    XCTAssertEqual(application.inherited.realtimeLimitPpb, 300_000_000)
    XCTAssertEqual(application.inherited.denials, 3)
    XCTAssertTrue(application.inherited.killOnClose)
  }

  func testCreationDefaultWidthsAreNarrowedByCeilingAndUpdateKeepsCurrentWidth() {
    var narrow = ceiling
    narrow.maxThreads = 100
    narrow.maxHandlesPerProcess = 90
    let created = normalizeJobControlPolicy(
      requestedPolicy(threads: 0, handles: 0), ceiling: narrow,
      inherited: inherited(), creating: true)
    XCTAssertEqual(created.maxThreads, 100)
    XCTAssertEqual(created.maxHandlesPerProcess, 90)

    let updated = normalizeJobControlPolicy(
      requestedPolicy(threads: 0, handles: 0), ceiling: ceiling,
      inherited: inherited(), creating: false)
    XCTAssertEqual(updated.maxThreads, ceiling.maxThreads)
    XCTAssertEqual(updated.maxHandlesPerProcess, ceiling.maxHandlesPerProcess)
  }

  // MARK: - Job.setPolicy

  private func setPolicy(
    admission: JobHandleResolutionEvidence = .present(koid: 71),
    operand: JobPolicyOperandWireAssessment? = nil,
    publication: JobHandleResolutionEvidence = .present(koid: 71),
    requested: JobPolicyFacts? = nil,
    store: JobPolicyStoreEvidence = .accepted,
    inheritedFacts: JobPolicyInheritedWireFacts? = nil
  ) -> JobSetPolicyWirePlan {
    let facts = requested ?? requestedPolicy()
    return assessJobSetPolicyControlWire(
      admissionResolution: admission,
      operand: operand ?? .valid(facts),
      publicationResolution: publication,
      ceiling: ceiling,
      inherited: inheritedFacts ?? inherited(),
      store: store)
  }

  func testSetPolicyAdmissionResolutionPrecedesOperandAccess() {
    for (resolution, error) in [
      (JobHandleResolutionEvidence.missing, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.lackingRights, .accessDenied),
    ] {
      let plan = setPolicy(
        admission: resolution,
        operand: .refused(.policyCopyFailed),
        publication: .missing)
      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertEqual(plan.steps, [.resolveJobHandleAtAdmission])
    }
  }

  func testSetPolicyMalformedOperandPrecedesRepublicationAndTreeEvidence() {
    let plan = setPolicy(
      operand: .refused(.invalidPolicySpan(.misaligned)), publication: .missing)
    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(
      plan.steps, [.resolveJobHandleAtAdmission, .validateAndCopyPolicyOperand])
  }

  func testSetPolicyRepublicationPrecedesCeilingEvidence() {
    let plan = setPolicy(publication: .lackingRights)
    XCTAssertEqual(plan.outcome, .refused(.accessDenied))
    XCTAssertEqual(
      plan.steps,
      [
        .resolveJobHandleAtAdmission, .validateAndCopyPolicyOperand,
        .republishJobHandle,
      ])
  }

  func testSetPolicyLooseningIsAccessDeniedBeforeStore() {
    let loose = requestedPolicy(processes: ceiling.maxProcesses + 1)
    let plan = setPolicy(requested: loose, store: .refused)
    XCTAssertEqual(plan.outcome, .refused(.accessDenied))
    XCTAssertEqual(
      plan.steps,
      [
        .resolveJobHandleAtAdmission, .validateAndCopyPolicyOperand,
        .republishJobHandle, .inspectPolicyCeiling, .comparePolicyTightening,
      ])
  }

  func testSetPolicyStoreFailureIsBadStateAfterTightening() {
    let plan = setPolicy(store: .refused)
    XCTAssertEqual(plan.outcome, .refused(.badState))
    XCTAssertEqual(
      plan.steps,
      [
        .resolveJobHandleAtAdmission, .validateAndCopyPolicyOperand,
        .republishJobHandle, .inspectPolicyCeiling, .comparePolicyTightening,
        .serializeAndStorePolicy,
      ])
  }

  func testSetPolicyTighteningAppliesNormalizedPolicyAndKicksMembers() {
    let plan = setPolicy()
    guard case .applied(let policy, let kicks) = plan.outcome else {
      XCTFail("tightened policy was refused: \(plan.outcome)")
      return
    }
    XCTAssertTrue(kicks)
    XCTAssertEqual(policy.maxProcesses, 2)
    XCTAssertEqual(policy.maxThreads, 4)
    XCTAssertEqual(policy.maxHandlesPerProcess, 16)
    XCTAssertEqual(policy.memoryLimit, 1 << 20)
    XCTAssertEqual(policy.cpuShare, 40)
    XCTAssertEqual(policy.maxQos, 2)
    XCTAssertEqual(policy.inherited.realtimeLimitPpb, 300_000_000)
    XCTAssertEqual(policy.inherited.denials, 3)
    XCTAssertEqual(
      plan.steps,
      [
        .resolveJobHandleAtAdmission, .validateAndCopyPolicyOperand,
        .republishJobHandle, .inspectPolicyCeiling, .comparePolicyTightening,
        .serializeAndStorePolicy, .visitMemberProcesses,
      ])
  }

  func testSetPolicyExactRestatementKicksNobody() {
    let restated = requestedPolicy(
      processes: ceiling.maxProcesses, threads: ceiling.maxThreads,
      handles: ceiling.maxHandlesPerProcess, memory: ceiling.memoryLimit,
      cpu: ceiling.cpuShare, qos: ceiling.maxQos, flags: 2)
    let plan = setPolicy(requested: restated)
    guard case .applied(_, let kicks) = plan.outcome else {
      XCTFail("restated policy was refused: \(plan.outcome)")
      return
    }
    XCTAssertFalse(kicks)
    XCTAssertFalse(plan.steps.contains(.visitMemberProcesses))
  }

  // MARK: - Job.create

  private func create(
    admission: JobHandleResolutionEvidence = .present(koid: 71),
    operand: JobPolicyOperandWireAssessment? = nil,
    mint: JobMintEvidence = .minted,
    publication: JobHandleResolutionEvidence = .present(koid: 71),
    requested: JobPolicyFacts? = nil,
    registration: JobTreeRegistrationEvidence = .registered,
    installation: JobHandleInstallationEvidence = .installed(name: 99)
  ) -> JobCreateWirePlan {
    assessJobCreateControlWire(
      admissionResolution: admission,
      operand: operand ?? .valid(requested ?? requestedPolicy()),
      mint: mint,
      publicationResolution: publication,
      ceiling: ceiling,
      inherited: inherited(),
      treeRegistration: registration,
      handleInstallation: installation)
  }

  func testCreateAdmissionAndOperandPrecedeMint() {
    let admission = create(
      admission: .missing, operand: .refused(.policyCopyFailed), mint: .exhausted)
    XCTAssertEqual(admission.outcome, .refused(.invalidHandle))
    XCTAssertEqual(admission.steps, [.resolveJobHandleAtAdmission])

    let operand = create(operand: .refused(.policyCopyFailed), mint: .exhausted)
    XCTAssertEqual(operand.outcome, .refused(.invalidArgument))
    XCTAssertEqual(
      operand.steps, [.resolveJobHandleAtAdmission, .validateAndCopyPolicyOperand])
  }

  func testCreateMintExhaustionIsOutOfMemoryWithoutRepublication() {
    let plan = create(mint: .exhausted, publication: .missing)
    XCTAssertEqual(plan.outcome, .refused(.outOfMemory))
    XCTAssertEqual(
      plan.steps,
      [
        .resolveJobHandleAtAdmission, .validateAndCopyPolicyOperand, .mintJobObject,
      ])
  }

  func testCreateRepublicationFailureUnmintsBeforeTreeEvidence() {
    for (resolution, error) in [
      (JobHandleResolutionEvidence.missing, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.lackingRights, .accessDenied),
    ] {
      let plan = create(publication: resolution, registration: .refused)
      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertEqual(
        plan.steps,
        [
          .resolveJobHandleAtAdmission, .validateAndCopyPolicyOperand, .mintJobObject,
          .republishJobHandle, .unmintJobObject,
        ])
    }
  }

  func testCreateLooseningUnmintsWithoutRegistration() {
    let loose = requestedPolicy(processes: ceiling.maxProcesses + 1)
    let plan = create(requested: loose, registration: .refused)
    XCTAssertEqual(plan.outcome, .refused(.accessDenied))
    XCTAssertEqual(
      plan.steps,
      [
        .resolveJobHandleAtAdmission, .validateAndCopyPolicyOperand, .mintJobObject,
        .republishJobHandle, .inspectPolicyCeiling, .comparePolicyTightening,
        .unmintJobObject,
      ])
  }

  func testCreateRegistrationRefusalUnmintsMintedObject() {
    let plan = create(registration: .refused)
    XCTAssertEqual(plan.outcome, .refused(.tooManyHandles))
    XCTAssertEqual(
      plan.steps,
      [
        .resolveJobHandleAtAdmission, .validateAndCopyPolicyOperand, .mintJobObject,
        .republishJobHandle, .inspectPolicyCeiling, .comparePolicyTightening,
        .registerJobInTree, .unmintJobObject,
      ])
  }

  func testCreateParentReplacementBetweenResolutionsFailsRegistrationExactly() {
    let plan = create(
      admission: .present(koid: 71), publication: .present(koid: 72),
      registration: .registered)
    XCTAssertEqual(plan.outcome, .refused(.tooManyHandles))
    XCTAssertTrue(plan.steps.contains(.registerJobInTree))
    XCTAssertTrue(plan.steps.contains(.unmintJobObject))
    XCTAssertFalse(plan.steps.contains(.withdrawTreeRegistration))
  }

  func testCreateInstallFailureWithdrawsRegistrationBeforeUnmint() {
    let plan = create(installation: .refused)
    XCTAssertEqual(plan.outcome, .refused(.tooManyHandles))
    XCTAssertEqual(
      plan.steps,
      [
        .resolveJobHandleAtAdmission, .validateAndCopyPolicyOperand, .mintJobObject,
        .republishJobHandle, .inspectPolicyCeiling, .comparePolicyTightening,
        .registerJobInTree, .installJobHandle, .withdrawTreeRegistration,
        .unmintJobObject,
      ])
  }

  func testCreateSuccessInstallsExactNameAndNormalizedPolicy() {
    let request = requestedPolicy(threads: 0, handles: 0, memory: 0, cpu: 0)
    let plan = create(requested: request, installation: .installed(name: 0x1234))
    guard case .installed(let name, let policy) = plan.outcome else {
      XCTFail("creation was refused: \(plan.outcome)")
      return
    }
    XCTAssertEqual(name, 0x1234)
    XCTAssertEqual(policy.maxThreads, jobControlDefaultThreadsPerProcess)
    XCTAssertEqual(policy.maxHandlesPerProcess, jobControlDefaultHandlesPerProcess)
    XCTAssertEqual(policy.memoryLimit, ceiling.memoryLimit)
    XCTAssertEqual(policy.cpuShare, ceiling.cpuShare)
    XCTAssertEqual(policy.inherited.realtimeLimitPpb, 300_000_000)
    XCTAssertEqual(policy.inherited.denials, 3)
    XCTAssertEqual(
      plan.steps,
      [
        .resolveJobHandleAtAdmission, .validateAndCopyPolicyOperand, .mintJobObject,
        .republishJobHandle, .inspectPolicyCeiling, .comparePolicyTightening,
        .registerJobInTree, .installJobHandle,
      ])
  }
}
