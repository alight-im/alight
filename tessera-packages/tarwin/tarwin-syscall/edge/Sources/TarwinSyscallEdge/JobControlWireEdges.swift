import TarwinSyscallExact

/// Independent wire oracle for the job-control calls of LibTessera section 11
/// and Tarwin sections 9.3.3, 11.1 and 11.5. The operand-shape oracle of
/// EX-285 decides whether a fixed JobPolicy record is well formed; this file
/// models the mutable object evidence after that shape: exact job type and
/// Manage rights, the admission/republication resolutions either side of user-memory
/// copying, idempotent state transitions, subtree kicks, exactly-once job
/// termination publication, policy tightening and creation rollback. The
/// handle table, job tree, object allocator, scheduler and machine memory
/// remain implementation evidence represented by the explicit values below.

/// Resolution of a job handle in the caller's own table. As in the generic
/// handle surface, every absent publication is InvalidHandle; salt and
/// generation detail are not distinct wire outcomes.
public enum JobHandleResolutionEvidence: Equatable, Sendable {
  case missing
  case wrongType
  case lackingRights
  case present(koid: UInt64)

  public var refusal: SyscallErrorCode? {
    switch self {
    case .missing: .invalidHandle
    case .wrongType: .wrongType
    case .lackingRights: .accessDenied
    case .present: nil
    }
  }

  public var koid: UInt64? {
    guard case .present(let koid) = self else { return nil }
    return koid
  }
}

// MARK: - Job.kill / Job.freeze / Job.thaw

public enum JobStateControlWireOperation: Equatable, Sendable {
  case kill
  case freeze
  case thaw
}

/// The job-tree facts that decide a state-control transition. `unreachable`
/// is stale registry evidence, not malformed user input. In a live job the
/// own bits and strict-ancestor bits are separate because inheritance decides
/// both whether a transition changes current standing and whether a latent
/// own bit must still be stored for a later ancestor thaw.
public enum JobControlTreeEvidence: Equatable, Sendable {
  case unreachable
  case live(
    ownFrozen: Bool, ownKilled: Bool,
    ancestorFrozen: Bool, ancestorKilled: Bool
  )
}

public enum JobControlTransitionWire: Equatable, Sendable {
  /// The effective standing of at least one member can change. Exactly this
  /// case visits the affected member subtree for scheduler rechecks.
  case changed
  /// The job's own bit changed but an ancestor already imposed the same
  /// effective state, so no current member standing changed.
  case latent
  /// The requested bit was already present. The call succeeds without a
  /// member walk or a second notification wave.
  case unchanged
}

public struct JobStateControlWireEffect: Equatable, Sendable {
  public var transition: JobControlTransitionWire
  public var kicksMemberProcesses: Bool
  /// A first kill of this job performs the object layer's exactly-once Dead
  /// publication scan even when an ancestor already made every member
  /// terminal. Freeze and thaw never perform that scan.
  public var scansTerminationPublications: Bool

  public init(
    transition: JobControlTransitionWire,
    kicksMemberProcesses: Bool,
    scansTerminationPublications: Bool
  ) {
    self.transition = transition
    self.kicksMemberProcesses = kicksMemberProcesses
    self.scansTerminationPublications = scansTerminationPublications
  }
}

public enum JobStateControlWireOutcome: Equatable, Sendable {
  case applied(JobStateControlWireEffect)
  case refused(SyscallErrorCode)
}

public enum JobStateControlWireStep: Equatable, Sendable {
  case resolveJobHandle
  case inspectJobTreeState
  case publishStateTransition
  case visitMemberProcesses
  case publishTerminationTransitions
}

public struct JobStateControlWirePlan: Equatable, Sendable {
  public var outcome: JobStateControlWireOutcome
  public var steps: [JobStateControlWireStep]

  public init(outcome: JobStateControlWireOutcome, steps: [JobStateControlWireStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate the one-word state-control calls. Every bit pattern is first a
/// handle name; exact Job type and Manage rights precede all tree evidence.
/// Freeze and thaw refuse a job anywhere inside a killed subtree before they
/// consider whether their own bit is already correct. Kill remains valid in
/// that state: it is the terminal transition itself, and repeated kills are
/// successful no-ops rather than new member-notification waves.
public func assessJobStateControlWire(
  operation: JobStateControlWireOperation,
  resolution: JobHandleResolutionEvidence,
  tree: JobControlTreeEvidence
) -> JobStateControlWirePlan {
  var steps: [JobStateControlWireStep] = [.resolveJobHandle]
  if let refusal = resolution.refusal {
    return JobStateControlWirePlan(outcome: .refused(refusal), steps: steps)
  }
  steps.append(.inspectJobTreeState)
  guard case .live(
    let ownFrozen, let ownKilled, let ancestorFrozen, let ancestorKilled) = tree
  else {
    return JobStateControlWirePlan(outcome: .refused(.badState), steps: steps)
  }

  switch operation {
  case .kill:
    guard !ownKilled else {
      return JobStateControlWirePlan(
        outcome: .applied(
          JobStateControlWireEffect(
            transition: .unchanged, kicksMemberProcesses: false,
            scansTerminationPublications: false)),
        steps: steps)
    }
    steps.append(.publishStateTransition)
    if ancestorKilled {
      steps.append(.publishTerminationTransitions)
      return JobStateControlWirePlan(
        outcome: .applied(
          JobStateControlWireEffect(
            transition: .latent, kicksMemberProcesses: false,
            scansTerminationPublications: true)),
        steps: steps)
    }
    steps.append(.visitMemberProcesses)
    steps.append(.publishTerminationTransitions)
    return JobStateControlWirePlan(
      outcome: .applied(
        JobStateControlWireEffect(
          transition: .changed, kicksMemberProcesses: true,
          scansTerminationPublications: true)),
      steps: steps)

  case .freeze, .thaw:
    guard !ownKilled && !ancestorKilled else {
      return JobStateControlWirePlan(outcome: .refused(.badState), steps: steps)
    }
    let target = operation == .freeze
    guard ownFrozen != target else {
      return JobStateControlWirePlan(
        outcome: .applied(
          JobStateControlWireEffect(
            transition: .unchanged, kicksMemberProcesses: false,
            scansTerminationPublications: false)),
        steps: steps)
    }
    steps.append(.publishStateTransition)
    if ancestorFrozen {
      return JobStateControlWirePlan(
        outcome: .applied(
          JobStateControlWireEffect(
            transition: .latent, kicksMemberProcesses: false,
            scansTerminationPublications: false)),
        steps: steps)
    }
    steps.append(.visitMemberProcesses)
    return JobStateControlWirePlan(
      outcome: .applied(
        JobStateControlWireEffect(
          transition: .changed, kicksMemberProcesses: true,
          scansTerminationPublications: false)),
      steps: steps)
  }
}

// MARK: - Policy normalization and evidence

/// Policy axes the public JobPolicy record cannot name. They are inherited
/// from the effective ceiling exactly as the production object policy carries
/// them; the ABI can narrow only through future mechanisms outside this wire.
public struct JobPolicyInheritedWireFacts: Equatable, Sendable {
  public var realtimeLimitPpb: UInt64?
  public var jetsamBand: UInt8
  public var ioRank: UInt8
  public var entitlements: UInt64
  public var denials: UInt32
  public var killOnClose: Bool

  public init(
    realtimeLimitPpb: UInt64? = nil, jetsamBand: UInt8, ioRank: UInt8,
    entitlements: UInt64, denials: UInt32, killOnClose: Bool
  ) {
    self.realtimeLimitPpb = realtimeLimitPpb
    self.jetsamBand = jetsamBand
    self.ioRank = ioRank
    self.entitlements = entitlements
    self.denials = denials
    self.killOnClose = killOnClose
  }
}

/// The complete normalized policy relevant to the job-control wire. Public
/// zero widths have already been resolved by creation/update rules; memory
/// and CPU zero inheritance have already been resolved; denials are the union
/// of the caller's bits and the ceiling's inherited bits.
public struct JobPolicyApplicationWireFacts: Equatable, Sendable {
  public var maxProcesses: UInt32
  public var maxThreads: UInt32
  public var maxHandlesPerProcess: UInt32
  public var memoryLimit: UInt64
  public var cpuShare: UInt32
  public var maxQos: UInt32
  public var inherited: JobPolicyInheritedWireFacts

  public init(
    maxProcesses: UInt32, maxThreads: UInt32, maxHandlesPerProcess: UInt32,
    memoryLimit: UInt64, cpuShare: UInt32, maxQos: UInt32,
    inherited: JobPolicyInheritedWireFacts
  ) {
    self.maxProcesses = maxProcesses
    self.maxThreads = maxThreads
    self.maxHandlesPerProcess = maxHandlesPerProcess
    self.memoryLimit = memoryLimit
    self.cpuShare = cpuShare
    self.maxQos = maxQos
    self.inherited = inherited
  }
}

public let jobControlDefaultThreadsPerProcess: UInt32 = 8_192
public let jobControlDefaultHandlesPerProcess: UInt32 = 65_536

/// Normalize an already valid copied JobPolicy against the effective ceiling.
/// Creation gives unstated widths the architectural default narrowed by the
/// ceiling. Updating an existing job keeps the current width. In either case
/// the realtime ceiling is carried forward rather than reset merely because
/// the ABI record has no realtime field.
public func normalizeJobControlPolicy(
  _ requested: JobPolicyFacts,
  ceiling: JobPolicyCeilingFacts,
  inherited: JobPolicyInheritedWireFacts,
  creating: Bool
) -> JobPolicyApplicationWireFacts {
  var carried = inherited
  carried.denials = inherited.denials | requested.flags
  return JobPolicyApplicationWireFacts(
    maxProcesses: requested.maxProcesses,
    maxThreads: resolveJobPolicyWidth(
      requested: requested.maxThreads, ceiling: ceiling.maxThreads,
      systemDefault: jobControlDefaultThreadsPerProcess, creating: creating),
    maxHandlesPerProcess: resolveJobPolicyWidth(
      requested: requested.maxHandlesPerProcess, ceiling: ceiling.maxHandlesPerProcess,
      systemDefault: jobControlDefaultHandlesPerProcess, creating: creating),
    memoryLimit: requested.memoryLimit == 0 ? ceiling.memoryLimit : requested.memoryLimit,
    cpuShare: requested.cpuShare == 0 ? ceiling.cpuShare : requested.cpuShare,
    maxQos: requested.maxQos,
    inherited: carried)
}

/// The effective policy in force before an update, in the same normalized
/// representation as a proposed replacement.
public func currentJobControlPolicy(
  ceiling: JobPolicyCeilingFacts,
  inherited: JobPolicyInheritedWireFacts
) -> JobPolicyApplicationWireFacts {
  JobPolicyApplicationWireFacts(
    maxProcesses: ceiling.maxProcesses,
    maxThreads: ceiling.maxThreads,
    maxHandlesPerProcess: ceiling.maxHandlesPerProcess,
    memoryLimit: ceiling.memoryLimit,
    cpuShare: ceiling.cpuShare,
    maxQos: ceiling.maxQos,
    inherited: inherited)
}

// MARK: - Job.setPolicy

public enum JobPolicyStoreEvidence: Equatable, Sendable {
  case accepted
  case refused
}

public enum JobSetPolicyWireOutcome: Equatable, Sendable {
  case applied(policy: JobPolicyApplicationWireFacts, kicksMemberProcesses: Bool)
  case refused(SyscallErrorCode)
}

public enum JobSetPolicyWireStep: Equatable, Sendable {
  case resolveJobHandleAtAdmission
  case validateAndCopyPolicyOperand
  case republishJobHandle
  case inspectPolicyCeiling
  case comparePolicyTightening
  case serializeAndStorePolicy
  case visitMemberProcesses
}

public struct JobSetPolicyWirePlan: Equatable, Sendable {
  public var outcome: JobSetPolicyWireOutcome
  public var steps: [JobSetPolicyWireStep]

  public init(outcome: JobSetPolicyWireOutcome, steps: [JobSetPolicyWireStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate the mutable-evidence order of Job.setPolicy. Exact Job Manage
/// authority at admission precedes the user-memory copy because copying is a
/// user access. Since the admission lock cannot be held across that copy,
/// current handle state is republished before the tree ceiling is examined.
/// A loosening is AccessDenied and stores nothing. A successful restatement
/// of the policy already in force kicks nobody; only a replacement whose
/// normalized policy differs visits the affected member subtree.
public func assessJobSetPolicyControlWire(
  admissionResolution: JobHandleResolutionEvidence,
  operand: JobPolicyOperandWireAssessment,
  publicationResolution: JobHandleResolutionEvidence,
  ceiling: JobPolicyCeilingFacts,
  inherited: JobPolicyInheritedWireFacts,
  store: JobPolicyStoreEvidence
) -> JobSetPolicyWirePlan {
  var steps: [JobSetPolicyWireStep] = [.resolveJobHandleAtAdmission]
  if let refusal = admissionResolution.refusal {
    return JobSetPolicyWirePlan(outcome: .refused(refusal), steps: steps)
  }
  steps.append(.validateAndCopyPolicyOperand)
  guard case .valid(let requested) = operand else {
    return JobSetPolicyWirePlan(outcome: .refused(.invalidArgument), steps: steps)
  }
  steps.append(.republishJobHandle)
  if let refusal = publicationResolution.refusal {
    return JobSetPolicyWirePlan(outcome: .refused(refusal), steps: steps)
  }
  steps.append(.inspectPolicyCeiling)
  steps.append(.comparePolicyTightening)
  guard jobPolicyTightens(requested, ceiling: ceiling) else {
    return JobSetPolicyWirePlan(outcome: .refused(.accessDenied), steps: steps)
  }
  steps.append(.serializeAndStorePolicy)
  guard store == .accepted else {
    return JobSetPolicyWirePlan(outcome: .refused(.badState), steps: steps)
  }
  let replacement = normalizeJobControlPolicy(
    requested, ceiling: ceiling, inherited: inherited, creating: false)
  let changed = replacement != currentJobControlPolicy(ceiling: ceiling, inherited: inherited)
  if changed { steps.append(.visitMemberProcesses) }
  return JobSetPolicyWirePlan(
    outcome: .applied(policy: replacement, kicksMemberProcesses: changed), steps: steps)
}

// MARK: - Job.create

public enum JobMintEvidence: Equatable, Sendable {
  case minted
  case exhausted
}

public enum JobTreeRegistrationEvidence: Equatable, Sendable {
  case registered
  case refused
}

public enum JobHandleInstallationEvidence: Equatable, Sendable {
  case installed(name: UInt64)
  case refused
}

public enum JobCreateWireOutcome: Equatable, Sendable {
  case installed(name: UInt64, policy: JobPolicyApplicationWireFacts)
  case refused(SyscallErrorCode)
}

public enum JobCreateWireStep: Equatable, Sendable {
  case resolveJobHandleAtAdmission
  case validateAndCopyPolicyOperand
  case mintJobObject
  case republishJobHandle
  case inspectPolicyCeiling
  case comparePolicyTightening
  case registerJobInTree
  case installJobHandle
  case withdrawTreeRegistration
  case unmintJobObject
}

public struct JobCreateWirePlan: Equatable, Sendable {
  public var outcome: JobCreateWireOutcome
  public var steps: [JobCreateWireStep]

  public init(outcome: JobCreateWireOutcome, steps: [JobCreateWireStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate Job.create's allocation and publication edges. The parent job's
/// authority is proved before the fixed policy is copied; the object mint is
/// outside the tree/table locks but after that copy. A later failure is
/// totally rolled back: mint exhaustion is OutOfMemory, loss of the
/// republished capability is its exact handle error, loosening is
/// AccessDenied, and either tree-registration or handle-installation refusal
/// is TooManyHandles. When installation fails, the child registration is
/// withdrawn before the mint is returned; no partial child remains visible.
/// A replacement of the parent handle name with a different job between the
/// two resolutions fails registration because the minted owner does not match
/// the current parent object.
public func assessJobCreateControlWire(
  admissionResolution: JobHandleResolutionEvidence,
  operand: JobPolicyOperandWireAssessment,
  mint: JobMintEvidence,
  publicationResolution: JobHandleResolutionEvidence,
  ceiling: JobPolicyCeilingFacts,
  inherited: JobPolicyInheritedWireFacts,
  treeRegistration: JobTreeRegistrationEvidence,
  handleInstallation: JobHandleInstallationEvidence
) -> JobCreateWirePlan {
  var steps: [JobCreateWireStep] = [.resolveJobHandleAtAdmission]
  if let refusal = admissionResolution.refusal {
    return JobCreateWirePlan(outcome: .refused(refusal), steps: steps)
  }
  steps.append(.validateAndCopyPolicyOperand)
  guard case .valid(let requested) = operand else {
    return JobCreateWirePlan(outcome: .refused(.invalidArgument), steps: steps)
  }
  steps.append(.mintJobObject)
  guard mint == .minted else {
    return JobCreateWirePlan(outcome: .refused(.outOfMemory), steps: steps)
  }
  steps.append(.republishJobHandle)
  if let refusal = publicationResolution.refusal {
    steps.append(.unmintJobObject)
    return JobCreateWirePlan(outcome: .refused(refusal), steps: steps)
  }
  steps.append(.inspectPolicyCeiling)
  steps.append(.comparePolicyTightening)
  guard jobPolicyTightens(requested, ceiling: ceiling) else {
    steps.append(.unmintJobObject)
    return JobCreateWirePlan(outcome: .refused(.accessDenied), steps: steps)
  }
  steps.append(.registerJobInTree)
  let sameJob = admissionResolution.koid == publicationResolution.koid
  guard sameJob && treeRegistration == .registered else {
    steps.append(.unmintJobObject)
    return JobCreateWirePlan(outcome: .refused(.tooManyHandles), steps: steps)
  }
  steps.append(.installJobHandle)
  guard case .installed(let name) = handleInstallation else {
    steps.append(.withdrawTreeRegistration)
    steps.append(.unmintJobObject)
    return JobCreateWirePlan(outcome: .refused(.tooManyHandles), steps: steps)
  }
  let policy = normalizeJobControlPolicy(
    requested, ceiling: ceiling, inherited: inherited, creating: true)
  return JobCreateWirePlan(outcome: .installed(name: name, policy: policy), steps: steps)
}
