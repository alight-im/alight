import TarwinSyscallExact

/// Independent mutable-evidence oracle for the train-private suspended-thread
/// creation and start calls. EX-285 decides the register, stack, guard and
/// immutable TCB input shape; this file models the transaction after that
/// frozen input reaches the mutable thread pool, machine-context allocator,
/// process registry and handle table. Those machines remain implementation
/// evidence and enter the oracle only through the explicit evidence values
/// below.

private func threadControlResolutionRefusal(
  _ resolution: TaskHandleResolutionEvidence
) -> SyscallErrorCode? {
  switch resolution {
  case .missing: .invalidHandle
  case .wrongType: .wrongType
  case .lackingRights: .accessDenied
  case .present: nil
  }
}

// MARK: - Thread.create

/// Minting the object that will become the suspended thread. The owner-
/// terminated case is machine evidence: a process that began exiting before
/// the mint cannot accept a new thread even though the caller's input is
/// otherwise valid.
public enum ThreadObjectMintControlEvidence: Equatable, Sendable {
  case minted(threadKoid: UInt64)
  case ownerTerminated
  case unavailable
}

/// Architecture/memory preparation of the user stack, guard, control block,
/// shadow stack, kernel stack and initial machine context.
public enum ThreadMachinePreparationEvidence: Equatable, Sendable {
  case ready
  case invalidArgument
  case outOfMemory
}

/// Admission of the prepared thread into the calling process and job
/// accounting. The cases are those of the object layer's admission lattice.
public enum ThreadAdmissionControlEvidence: Equatable, Sendable {
  case added
  case quota
  case noSpace
  case invalid
  case denied

  public var refusal: SyscallErrorCode? {
    switch self {
    case .added: nil
    case .quota: .quotaExceeded
    case .noSpace: .outOfMemory
    case .invalid, .denied: .badState
    }
  }
}

/// Installation of the creator-visible handle after admission. Limit and
/// table-corruption refusals have different wire errors; both roll back the
/// admission before the machine context is discarded.
public enum ThreadHandleInstallationControlEvidence: Equatable, Sendable {
  case installed(name: UInt64)
  case limit
  case invalidHandle
  case accessDenied

  public var refusal: SyscallErrorCode? {
    switch self {
    case .installed: nil
    case .limit: .quotaExceeded
    case .invalidHandle, .accessDenied: .badState
    }
  }
}

/// Mutable evidence behind one already valid frozen Thread.create input.
public struct ThreadCreationControlEvidence: Equatable, Sendable {
  public var threadSpaceBound: Bool
  public var mint: ThreadObjectMintControlEvidence
  public var preparation: ThreadMachinePreparationEvidence
  /// The creator thread's current requested QoS when process registry
  /// evidence has one. Nil is the ordinary creation default of class 2.
  public var creatorQos: UInt8?
  /// The current job ceiling when live policy evidence exists. Nil leaves
  /// the inherited or default class unchanged.
  public var jobMaximumQos: UInt8?
  public var admission: ThreadAdmissionControlEvidence
  public var handleInstallation: ThreadHandleInstallationControlEvidence

  public init(
    threadSpaceBound: Bool,
    mint: ThreadObjectMintControlEvidence,
    preparation: ThreadMachinePreparationEvidence,
    creatorQos: UInt8?,
    jobMaximumQos: UInt8?,
    admission: ThreadAdmissionControlEvidence,
    handleInstallation: ThreadHandleInstallationControlEvidence
  ) {
    self.threadSpaceBound = threadSpaceBound
    self.mint = mint
    self.preparation = preparation
    self.creatorQos = creatorQos
    self.jobMaximumQos = jobMaximumQos
    self.admission = admission
    self.handleInstallation = handleInstallation
  }
}

public struct ThreadCreationControlSuccess: Equatable, Sendable {
  public var handle: UInt64
  public var threadKoid: UInt64
  /// The admitted initial QoS: creator class with realtime inheritance
  /// removed, then lowered to the live job ceiling.
  public var initialQos: UInt8

  public init(handle: UInt64, threadKoid: UInt64, initialQos: UInt8) {
    self.handle = handle
    self.threadKoid = threadKoid
    self.initialQos = initialQos
  }
}

public enum ThreadCreationControlOutcome: Equatable, Sendable {
  case created(ThreadCreationControlSuccess)
  case refused(SyscallErrorCode)
}

public enum ThreadCreationControlStep: Equatable, Sendable {
  case validateFrozenLaunchInput
  case inspectThreadSpace
  case mintThreadObject
  case prepareThreadMachineContext
  case unmintThreadObject
  case selectInheritedQos
  case admitThread
  case installThreadHandle
  case cancelThreadJoin
  case discardThreadMachineContext
}

public struct ThreadCreationControlPlan: Equatable, Sendable {
  public var outcome: ThreadCreationControlOutcome
  public var steps: [ThreadCreationControlStep]

  public init(outcome: ThreadCreationControlOutcome, steps: [ThreadCreationControlStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate Thread.create after its immutable input snapshot has already
/// passed EX-285. A machine-preparation refusal unmints the object because no
/// process registry edge exists yet. Once admission succeeds, handle-install
/// refusal must cancel that exact join before the machine context is
/// discarded. The operation never terminates the calling process: rollback
/// only removes the thread that this call made.
public func assessThreadCreationControlWire(
  evidence: ThreadCreationControlEvidence
) -> ThreadCreationControlPlan {
  var steps: [ThreadCreationControlStep] = [.validateFrozenLaunchInput]
  func refuse(_ error: SyscallErrorCode) -> ThreadCreationControlPlan {
    ThreadCreationControlPlan(outcome: .refused(error), steps: steps)
  }

  steps.append(.inspectThreadSpace)
  guard evidence.threadSpaceBound else { return refuse(.outOfMemory) }

  steps.append(.mintThreadObject)
  guard case .minted(let threadKoid) = evidence.mint else {
    return refuse(evidence.mint == .ownerTerminated ? .badState : .outOfMemory)
  }

  steps.append(.prepareThreadMachineContext)
  guard evidence.preparation == .ready else {
    steps.append(.unmintThreadObject)
    return refuse(
      evidence.preparation == .invalidArgument ? .invalidArgument : .outOfMemory)
  }

  steps.append(.selectInheritedQos)
  var qos = evidence.creatorQos ?? 2
  if qos > 4 { qos = 4 }
  if let ceiling = evidence.jobMaximumQos, ceiling < qos { qos = ceiling }

  steps.append(.admitThread)
  guard evidence.admission == .added else {
    steps.append(.discardThreadMachineContext)
    return refuse(evidence.admission.refusal ?? .internal)
  }

  steps.append(.installThreadHandle)
  guard case .installed(let handle) = evidence.handleInstallation else {
    steps.append(.cancelThreadJoin)
    steps.append(.discardThreadMachineContext)
    return refuse(evidence.handleInstallation.refusal ?? .internal)
  }

  return ThreadCreationControlPlan(
    outcome: .created(
      ThreadCreationControlSuccess(
        handle: handle, threadKoid: threadKoid, initialQos: qos)),
    steps: steps)
}

// MARK: - Thread.start

/// The registry facts that decide whether a resolved thread object can make
/// its first start. Every nonstartable registered state has the same wire
/// error, but the oracle keeps them separate so tests cannot collapse object
/// membership, launch evidence, lifecycle and job return-gate evidence into
/// one opaque boolean.
public enum ThreadStartTargetControlEvidence: Equatable, Sendable {
  case notInCallingProcess
  case missingLaunch
  case alreadyStartedOrTerminated
  case processExiting
  case returnGateTerminated
  case startable(threadKoid: UInt64)
}

public enum ThreadStartControlOutcome: Equatable, Sendable {
  case started(threadKoid: UInt64)
  case refused(SyscallErrorCode)
}

public enum ThreadStartControlStep: Equatable, Sendable {
  case resolveThreadHandle
  case inspectCallingProcessRegistryAndLifecycle
  case publishThreadStart
  case notifyScheduler
}

public struct ThreadStartControlPlan: Equatable, Sendable {
  public var outcome: ThreadStartControlOutcome
  public var steps: [ThreadStartControlStep]

  public init(outcome: ThreadStartControlOutcome, steps: [ThreadStartControlStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate Thread.start. Exact Thread type plus Manage precedes process
/// registry evidence; because thread capabilities never carry Transfer, a
/// live handle that is not in the caller's process is stale ownership
/// evidence rather than a cross-process operation. The scheduler notification
/// follows the atomic created-to-runnable publication and therefore occurs
/// at most once for a thread.
public func assessThreadStartControlWire(
  resolution: TaskHandleResolutionEvidence,
  target: ThreadStartTargetControlEvidence
) -> ThreadStartControlPlan {
  var steps: [ThreadStartControlStep] = [.resolveThreadHandle]
  if let error = threadControlResolutionRefusal(resolution) {
    return ThreadStartControlPlan(outcome: .refused(error), steps: steps)
  }
  steps.append(.inspectCallingProcessRegistryAndLifecycle)
  guard case .startable(let threadKoid) = target else {
    return ThreadStartControlPlan(outcome: .refused(.badState), steps: steps)
  }
  steps.append(.publishThreadStart)
  steps.append(.notifyScheduler)
  return ThreadStartControlPlan(
    outcome: .started(threadKoid: threadKoid), steps: steps)
}
