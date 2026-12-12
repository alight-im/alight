import TarwinSyscallExact

/// Exact wire and lifecycle edges of the process and thread control calls of
/// LibTessera sections 7 and 11 and Tarwin sections 11.3 through 11.5. These
/// plans cover the evidence order a direct trap issuer can observe: handle
/// resolution, current-caller selection, lifecycle claims, policy admission,
/// cached borrowed names and the exact terminal nature of the exit calls.
/// The job tree, process registries, handle table, scheduler and memory
/// cleanup remain implementation evidence; they enter the oracle only as the
/// explicit evidence values below.

/// Resolution of a process or thread handle in the caller's own table. The
/// table's precise salt/generation failure is intentionally collapsed: every
/// absent publication is InvalidHandle on the wire.
public enum TaskHandleResolutionEvidence: Equatable, Sendable {
  case missing
  case wrongType
  case lackingRights
  case present(koid: UInt64)
}

public enum TaskCallerEvidence: Equatable, Sendable {
  case present
  /// The machine has no live calling process or thread context. This is not
  /// user-controlled input; it is the stopped-caller edge the provider maps
  /// to BadState.
  case absent
}

public enum ProcessExitStateEvidence: Equatable, Sendable {
  case notExiting
  case exiting
}

public enum JobReturnGateEvidence: Equatable, Sendable {
  case run
  case frozen
  case terminate
}

// MARK: - Process.kill / Process.suspend / Process.resume

public enum ProcessControlWireOperation: Equatable, Sendable {
  case kill
  case suspend
  case resume
}

public enum ProcessControlWireEffect: Equatable, Sendable {
  /// This call claimed the process's first exit cause. The same serialized
  /// edge visits every admitted thread for a stop request.
  case exitClaimed
  /// A prior exit, kill, crash or job-kill claimant already owns the exit
  /// cause. Process.kill remains successful but neither rewrites the cause
  /// nor publishes a second stop wave.
  case exitAlreadyClaimed
  case suspended
  case resumed
}

public enum ProcessControlWireOutcome: Equatable, Sendable {
  case applied(ProcessControlWireEffect)
  case refused(SyscallErrorCode)
}

public enum ProcessControlWireStep: Equatable, Sendable {
  case resolveProcessHandle
  case inspectProcessLifecycle
  case publishControlEffect
}

public struct ProcessControlWirePlan: Equatable, Sendable {
  public var outcome: ProcessControlWireOutcome
  public var steps: [ProcessControlWireStep]

  public init(outcome: ProcessControlWireOutcome, steps: [ProcessControlWireStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate the handle-carried process-control calls. Every bit pattern is
/// first only a handle name; resolution requires exact Process type and the
/// Manage right. Kill is idempotent across an already claimed exit, while
/// suspension and resume are operations on a live process and are BadState
/// once any exit claimant exists. A repeated suspension or resume is a
/// successful restatement of the same Boolean state, not an error.
public func assessProcessControlWire(
  operation: ProcessControlWireOperation,
  resolution: TaskHandleResolutionEvidence,
  lifecycle: ProcessExitStateEvidence
) -> ProcessControlWirePlan {
  var steps: [ProcessControlWireStep] = [.resolveProcessHandle]
  switch resolution {
  case .missing:
    return ProcessControlWirePlan(outcome: .refused(.invalidHandle), steps: steps)
  case .wrongType:
    return ProcessControlWirePlan(outcome: .refused(.wrongType), steps: steps)
  case .lackingRights:
    return ProcessControlWirePlan(outcome: .refused(.accessDenied), steps: steps)
  case .present:
    break
  }

  steps.append(.inspectProcessLifecycle)
  switch operation {
  case .kill:
    guard lifecycle == .notExiting else {
      return ProcessControlWirePlan(outcome: .applied(.exitAlreadyClaimed), steps: steps)
    }
    steps.append(.publishControlEffect)
    return ProcessControlWirePlan(outcome: .applied(.exitClaimed), steps: steps)
  case .suspend, .resume:
    guard lifecycle == .notExiting else {
      return ProcessControlWirePlan(outcome: .refused(.badState), steps: steps)
    }
    steps.append(.publishControlEffect)
    return ProcessControlWirePlan(
      outcome: .applied(operation == .suspend ? .suspended : .resumed), steps: steps)
  }
}

// MARK: - Process.exit and Thread.exit

public enum ProcessExitWireEffect: Equatable, Sendable {
  /// The call is the first termination claimant and preserves the exit
  /// code's exact bit pattern as a signed Int64.
  case firstClaim(code: Int64)
  /// The process was already terminating. The successful terminal call does
  /// not replace the first claimant's cause or code.
  case alreadyTerminating
}

public enum ProcessExitWireOutcome: Equatable, Sendable {
  case terminal(ProcessExitWireEffect)
  case refused(SyscallErrorCode)
}

public enum ProcessExitWireStep: Equatable, Sendable {
  case selectCallingProcess
  case inspectExitClaim
  case publishExitClaim
  case stopAdmittedThreads
}

public struct ProcessExitWirePlan: Equatable, Sendable {
  public var outcome: ProcessExitWireOutcome
  public var steps: [ProcessExitWireStep]

  public init(outcome: ProcessExitWireOutcome, steps: [ProcessExitWireStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate Process.exit. Its code word has no malformed lattice: the ABI
/// defines it as the bit pattern of an Int64. Success never resumes the
/// caller. A call that arrives after another claimant is still terminal and
/// successful, but is a pure no-op toward the termination state; the first
/// claimant alone publishes the exit claim and thread-stop wave.
public func assessProcessExitWire(
  codeWord: UInt64,
  caller: TaskCallerEvidence,
  lifecycle: ProcessExitStateEvidence
) -> ProcessExitWirePlan {
  var steps: [ProcessExitWireStep] = [.selectCallingProcess]
  guard caller == .present else {
    return ProcessExitWirePlan(outcome: .refused(.badState), steps: steps)
  }
  steps.append(.inspectExitClaim)
  guard lifecycle == .notExiting else {
    return ProcessExitWirePlan(outcome: .terminal(.alreadyTerminating), steps: steps)
  }
  steps.append(.publishExitClaim)
  steps.append(.stopAdmittedThreads)
  return ProcessExitWirePlan(
    outcome: .terminal(.firstClaim(code: Int64(bitPattern: codeWord))), steps: steps)
}

public enum ThreadExitWireStep: Equatable, Sendable {
  case decodeExitCode
  case terminateCallingThread
}

public struct ThreadExitWirePlan: Equatable, Sendable {
  public var code: Int64
  public var steps: [ThreadExitWireStep]

  public init(code: Int64, steps: [ThreadExitWireStep]) {
    self.code = code
    self.steps = steps
  }
}

/// Thread.exit carries one arbitrary Int64 bit pattern and has no error
/// surface after arity validation: a successful kernel never resumes the
/// calling thread. User memory, the runtime's thread-local storage and the
/// final process-exit implication are downstream lifecycle evidence, not
/// additional wire input.
public func assessThreadExitWire(codeWord: UInt64) -> ThreadExitWirePlan {
  ThreadExitWirePlan(
    code: Int64(bitPattern: codeWord), steps: [.decodeExitCode, .terminateCallingThread])
}

// MARK: - Borrowed current-process and current-thread names

/// The ownership facts of a kernel-issued current-object name. Borrowed is
/// exact lifetime accounting, not a user-visible borrow of storage: the name
/// never counts in the object's closeable-handle population and can never
/// move to another process. Permanence is separate. Process.current may be
/// closed or replaced locally; Thread.current may not.
public struct BorrowedCurrentHandleFacts: Equatable, Sendable {
  public var countsInObjectHandleLifetime: Bool
  public var transferable: Bool
  public var permanent: Bool
  public var closeableLocally: Bool

  public init(
    countsInObjectHandleLifetime: Bool, transferable: Bool,
    permanent: Bool, closeableLocally: Bool
  ) {
    self.countsInObjectHandleLifetime = countsInObjectHandleLifetime
    self.transferable = transferable
    self.permanent = permanent
    self.closeableLocally = closeableLocally
  }
}

public let processCurrentBorrowedHandleFacts = BorrowedCurrentHandleFacts(
  countsInObjectHandleLifetime: false, transferable: false,
  permanent: false, closeableLocally: true)

public let threadCurrentBorrowedHandleFacts = BorrowedCurrentHandleFacts(
  countsInObjectHandleLifetime: false, transferable: false,
  permanent: true, closeableLocally: false)

/// Evidence after the fixed borrowed rights mask has been compared with the
/// object's maximum and after the job-tightened table capacity has been
/// measured. The cases are in the exact order of the table installation edge.
public enum BorrowedCurrentInstallEvidence: Equatable, Sendable {
  case rightsExceedObjectMaximum
  case tableFull
  case objectNotLive
  case installable(freshName: UInt64)
}

public enum CurrentProcessWireOutcome: Equatable, Sendable {
  case installed(name: UInt64, reusedCachedName: Bool)
  case refused(SyscallErrorCode)
}

public enum CurrentProcessWireStep: Equatable, Sendable {
  case selectCallingProcess
  case inspectProcessAndReturnGate
  case reuseCachedBorrowedName
  case validateFixedRights
  case measureTightenedTableCapacity
  case pinProcessObject
  case publishBorrowedName
}

public struct CurrentProcessWirePlan: Equatable, Sendable {
  public var outcome: CurrentProcessWireOutcome
  public var steps: [CurrentProcessWireStep]
  public var facts: BorrowedCurrentHandleFacts

  public init(
    outcome: CurrentProcessWireOutcome, steps: [CurrentProcessWireStep],
    facts: BorrowedCurrentHandleFacts
  ) {
    self.outcome = outcome
    self.steps = steps
    self.facts = facts
  }
}

/// Evaluate Process.current. The caller's process itself is selected before
/// any handle-table fact; a terminating job gate or an existing exit claim
/// makes the kernel-issued name unavailable even if an older cached name is
/// still published. A live cached generation is reused exactly. Otherwise
/// installation follows the table edge in order: fixed rights against the
/// object maximum, tightened capacity, live-object pin, then publication.
/// The provider reports a table installer's InvalidHandle as BadState because
/// the current process object is supposed to be pinned by lifecycle state.
public func assessProcessCurrentWire(
  caller: TaskCallerEvidence,
  lifecycle: ProcessExitStateEvidence,
  returnGate: JobReturnGateEvidence,
  cachedName: UInt64?,
  installation: BorrowedCurrentInstallEvidence
) -> CurrentProcessWirePlan {
  let facts = processCurrentBorrowedHandleFacts
  var steps: [CurrentProcessWireStep] = [.selectCallingProcess]
  func finish(_ outcome: CurrentProcessWireOutcome) -> CurrentProcessWirePlan {
    CurrentProcessWirePlan(outcome: outcome, steps: steps, facts: facts)
  }
  guard caller == .present else { return finish(.refused(.badState)) }

  steps.append(.inspectProcessAndReturnGate)
  guard lifecycle == .notExiting, returnGate != .terminate else {
    return finish(.refused(.badState))
  }

  steps.append(.reuseCachedBorrowedName)
  if let cachedName {
    return finish(.installed(name: cachedName, reusedCachedName: true))
  }

  steps.append(.validateFixedRights)
  if installation == .rightsExceedObjectMaximum { return finish(.refused(.accessDenied)) }
  steps.append(.measureTightenedTableCapacity)
  if installation == .tableFull { return finish(.refused(.tooManyHandles)) }
  steps.append(.pinProcessObject)
  if installation == .objectNotLive { return finish(.refused(.badState)) }
  guard case .installable(let freshName) = installation else {
    return finish(.refused(.internal))
  }
  steps.append(.publishBorrowedName)
  return finish(.installed(name: freshName, reusedCachedName: false))
}

/// Whether the scheduler-selected calling thread is still a live member of
/// the caller's process registry. A terminated thread has already left the
/// registry, so termination and absence are the same evidence at this edge.
public enum CurrentThreadRegistrationEvidence: Equatable, Sendable {
  case missingOrTerminated
  case admittedUnterminated
}

public enum CurrentThreadWireOutcome: Equatable, Sendable {
  case installed(name: UInt64, reusedCachedName: Bool)
  case refused(SyscallErrorCode)
}

public enum CurrentThreadWireStep: Equatable, Sendable {
  case selectCallingProcessAndThread
  case inspectProcessThreadAndReturnGate
  case reuseCachedBorrowedName
  case validateFixedRights
  case measureTightenedTableCapacity
  case pinThreadObject
  case publishBorrowedName
}

public struct CurrentThreadWirePlan: Equatable, Sendable {
  public var outcome: CurrentThreadWireOutcome
  public var steps: [CurrentThreadWireStep]
  public var facts: BorrowedCurrentHandleFacts

  public init(
    outcome: CurrentThreadWireOutcome, steps: [CurrentThreadWireStep],
    facts: BorrowedCurrentHandleFacts
  ) {
    self.outcome = outcome
    self.steps = steps
    self.facts = facts
  }
}

/// Evaluate Thread.current. In addition to the process and return-gate
/// facts of Process.current, the scheduler's nonzero thread identity must
/// still name an admitted, unterminated thread. Its cached borrowed name is
/// permanent, so close and replace never invalidate it; absence therefore
/// means the name has not been published yet in a live process.
public func assessThreadCurrentWire(
  caller: TaskCallerEvidence,
  lifecycle: ProcessExitStateEvidence,
  returnGate: JobReturnGateEvidence,
  thread: CurrentThreadRegistrationEvidence,
  cachedName: UInt64?,
  installation: BorrowedCurrentInstallEvidence
) -> CurrentThreadWirePlan {
  let facts = threadCurrentBorrowedHandleFacts
  var steps: [CurrentThreadWireStep] = [.selectCallingProcessAndThread]
  func finish(_ outcome: CurrentThreadWireOutcome) -> CurrentThreadWirePlan {
    CurrentThreadWirePlan(outcome: outcome, steps: steps, facts: facts)
  }
  guard caller == .present else { return finish(.refused(.badState)) }

  steps.append(.inspectProcessThreadAndReturnGate)
  guard lifecycle == .notExiting, returnGate != .terminate,
    thread == .admittedUnterminated
  else { return finish(.refused(.badState)) }

  steps.append(.reuseCachedBorrowedName)
  if let cachedName {
    return finish(.installed(name: cachedName, reusedCachedName: true))
  }

  steps.append(.validateFixedRights)
  if installation == .rightsExceedObjectMaximum { return finish(.refused(.accessDenied)) }
  steps.append(.measureTightenedTableCapacity)
  if installation == .tableFull { return finish(.refused(.tooManyHandles)) }
  steps.append(.pinThreadObject)
  if installation == .objectNotLive { return finish(.refused(.badState)) }
  guard case .installable(let freshName) = installation else {
    return finish(.refused(.internal))
  }
  steps.append(.publishBorrowedName)
  return finish(.installed(name: freshName, reusedCachedName: false))
}

// MARK: - Thread.id

/// Resolution of the handle presented to Thread.id. The provider's rights
/// requirement is exactly zero, so there is no access-denied lattice: every
/// rights mask satisfies it. Only publication and exact object type remain.
public enum ThreadIdHandleEvidence: Equatable, Sendable {
  case missing
  case wrongType
  case present(koid: UInt64)
}

public enum ThreadIdWireOutcome: Equatable, Sendable {
  case identifier(UInt64)
  case refused(SyscallErrorCode)
}

public enum ThreadIdWireStep: Equatable, Sendable {
  case resolveThreadHandle
  case readObjectKoid
}

public struct ThreadIdWirePlan: Equatable, Sendable {
  public var outcome: ThreadIdWireOutcome
  public var steps: [ThreadIdWireStep]

  public init(outcome: ThreadIdWireOutcome, steps: [ThreadIdWireStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Thread.id requires exact Thread type but no rights bit. It reads the
/// pinned object's never-reused koid and deliberately has no lifecycle
/// lattice: a live handle to a terminated thread still names the same object
/// until the handle itself is closed.
public func assessThreadIdWire(
  resolution: ThreadIdHandleEvidence
) -> ThreadIdWirePlan {
  var steps: [ThreadIdWireStep] = [.resolveThreadHandle]
  switch resolution {
  case .missing:
    return ThreadIdWirePlan(outcome: .refused(.invalidHandle), steps: steps)
  case .wrongType:
    return ThreadIdWirePlan(outcome: .refused(.wrongType), steps: steps)
  case .present(let koid):
    steps.append(.readObjectKoid)
    return ThreadIdWirePlan(outcome: .identifier(koid), steps: steps)
  }
}

// MARK: - Thread.kill

/// The lifecycle facts `Thread.kill` consults in the caller's own process.
/// The object layer does not distinguish runnable from blocked here: both
/// are started. A terminated thread has already been removed, so it is not
/// an admitted phase.
public enum ThreadAdmissionPhaseEvidence: Equatable, Sendable {
  case created
  case started
}

public enum ThreadRegistryEvidence: Equatable, Sendable {
  case absent
  case admitted(phase: ThreadAdmissionPhaseEvidence, stopRequested: Bool)
}

public enum ThreadKillWireOutcome: Equatable, Sendable {
  case stopPublished
  case refused(SyscallErrorCode)
}

public enum ThreadKillWireStep: Equatable, Sendable {
  case resolveOwnThreadHandle
  case inspectProcessAndThreadState
  case publishStopRequest
  case notifySchedulerStop
}

public struct ThreadKillWirePlan: Equatable, Sendable {
  public var outcome: ThreadKillWireOutcome
  public var steps: [ThreadKillWireStep]

  public init(outcome: ThreadKillWireOutcome, steps: [ThreadKillWireStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate Thread.kill after its single handle word has passed arity
/// validation. Resolution requires exact Thread type and Manage in the
/// caller's own nontransferable thread namespace. The mark is accepted once,
/// only for a started thread in a process with no exit claimant. Publication
/// of the stop request precedes the scheduler notification, so a late or
/// lost notification cannot make the thread runnable again; a repeated kill,
/// a never-started thread and an exiting process are BadState before any
/// duplicate notification.
public func assessThreadKillWire(
  resolution: TaskHandleResolutionEvidence,
  processExiting: Bool,
  registry: ThreadRegistryEvidence
) -> ThreadKillWirePlan {
  var steps: [ThreadKillWireStep] = [.resolveOwnThreadHandle]
  switch resolution {
  case .missing:
    return ThreadKillWirePlan(outcome: .refused(.invalidHandle), steps: steps)
  case .wrongType:
    return ThreadKillWirePlan(outcome: .refused(.wrongType), steps: steps)
  case .lackingRights:
    return ThreadKillWirePlan(outcome: .refused(.accessDenied), steps: steps)
  case .present:
    break
  }

  steps.append(.inspectProcessAndThreadState)
  guard !processExiting, case .admitted(let phase, let stopRequested) = registry,
    phase == .started, !stopRequested
  else { return ThreadKillWirePlan(outcome: .refused(.badState), steps: steps) }

  steps.append(.publishStopRequest)
  steps.append(.notifySchedulerStop)
  return ThreadKillWirePlan(outcome: .stopPublished, steps: steps)
}

// MARK: - Thread.setQos / Thread.setRealtime

public enum ThreadManagementWireOperation: Equatable, Sendable {
  case setQos(UInt32)
  case setRealtime(period: UInt64, computation: UInt64, constraint: UInt64)

  /// Every realtime reservation is in the realtime QoS class for ceiling
  /// and entitlement purposes.
  public var effectiveQos: UInt32 {
    switch self {
    case .setQos(let qos): qos
    case .setRealtime: 5
    }
  }
}

public enum ThreadSchedulerApplyEvidence: Equatable, Sendable {
  case ok
  case denied
  case notEntitled
  case badState
  case unsupported

  public var error: SyscallErrorCode? {
    switch self {
    case .ok: nil
    case .denied: .accessDenied
    case .notEntitled: .notEntitled
    case .badState: .badState
    case .unsupported: .unsupported
    }
  }
}

public enum ThreadPolicyWireOutcome: Equatable, Sendable {
  case applied(ThreadManagementWireOperation)
  case refused(SyscallErrorCode)
}

public enum ThreadPolicyWireStep: Equatable, Sendable {
  case validateScalarShape
  case resolveOwnThreadHandle
  case inspectThreadAndJobState
  case checkJobQosCeiling
  case checkRealtimeEntitlement
  case applySchedulerPolicy
  case recordRequestedQos
}

public struct ThreadPolicyWirePlan: Equatable, Sendable {
  public var outcome: ThreadPolicyWireOutcome
  public var steps: [ThreadPolicyWireStep]

  public init(outcome: ThreadPolicyWireOutcome, steps: [ThreadPolicyWireStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

private func assessValidThreadPolicyWire(
  operation: ThreadManagementWireOperation,
  resolution: TaskHandleResolutionEvidence,
  processExiting: Bool,
  registry: ThreadRegistryEvidence,
  jobPolicyAvailable: Bool,
  jobQosCeiling: UInt8,
  realtimeEntitled: Bool,
  scheduler: ThreadSchedulerApplyEvidence,
  steps initialSteps: [ThreadPolicyWireStep]
) -> ThreadPolicyWirePlan {
  var steps = initialSteps
  switch resolution {
  case .missing:
    return ThreadPolicyWirePlan(outcome: .refused(.invalidHandle), steps: steps)
  case .wrongType:
    return ThreadPolicyWirePlan(outcome: .refused(.wrongType), steps: steps)
  case .lackingRights:
    return ThreadPolicyWirePlan(outcome: .refused(.accessDenied), steps: steps)
  case .present:
    break
  }

  steps.append(.inspectThreadAndJobState)
  guard !processExiting, jobPolicyAvailable,
    case .admitted(_, let stopRequested) = registry, !stopRequested
  else { return ThreadPolicyWirePlan(outcome: .refused(.badState), steps: steps) }

  steps.append(.checkJobQosCeiling)
  guard operation.effectiveQos <= jobQosCeiling else {
    return ThreadPolicyWirePlan(outcome: .refused(.accessDenied), steps: steps)
  }

  if operation.effectiveQos == 5 {
    steps.append(.checkRealtimeEntitlement)
    guard realtimeEntitled else {
      return ThreadPolicyWirePlan(outcome: .refused(.notEntitled), steps: steps)
    }
  }

  steps.append(.applySchedulerPolicy)
  if let error = scheduler.error {
    return ThreadPolicyWirePlan(outcome: .refused(error), steps: steps)
  }
  steps.append(.recordRequestedQos)
  return ThreadPolicyWirePlan(outcome: .applied(operation), steps: steps)
}

/// Evaluate Thread.setQos in production edge order. Width and the closed
/// 0...5 scalar vocabulary are malformed-input facts before the first handle
/// lookup. After resolution, lifecycle admission precedes the job ceiling;
/// the realtime entitlement is consulted only for class 5; and the scheduler
/// is asked last. Only an accepted scheduler edge records the requested QoS
/// that later Object.info evidence reports.
public func assessThreadSetQosWirePlan(
  qosWord: UInt64,
  resolution: TaskHandleResolutionEvidence,
  processExiting: Bool,
  registry: ThreadRegistryEvidence,
  jobPolicyAvailable: Bool,
  jobQosCeiling: UInt8,
  realtimeEntitled: Bool,
  scheduler: ThreadSchedulerApplyEvidence
) -> ThreadPolicyWirePlan {
  var steps: [ThreadPolicyWireStep] = [.validateScalarShape]
  guard case .validQos(let qos) = assessThreadSetQosWire(qosWord) else {
    return ThreadPolicyWirePlan(outcome: .refused(.invalidArgument), steps: steps)
  }
  steps.append(.resolveOwnThreadHandle)
  return assessValidThreadPolicyWire(
    operation: .setQos(qos), resolution: resolution,
    processExiting: processExiting, registry: registry,
    jobPolicyAvailable: jobPolicyAvailable, jobQosCeiling: jobQosCeiling,
    realtimeEntitled: realtimeEntitled, scheduler: scheduler, steps: steps)
}

/// Evaluate Thread.setRealtime. Its wire lattice is exactly nonzero period
/// and computation <= constraint <= period. In particular zero computation
/// is not malformed trap input even though LibTessera's user-side helper
/// refuses it before entering the kernel; its admission is scheduler
/// evidence. The operation is realtime-class input for both the job ceiling
/// and the tessera.thread.realtime entitlement.
public func assessThreadSetRealtimeWirePlan(
  period: UInt64, computation: UInt64, constraint: UInt64,
  resolution: TaskHandleResolutionEvidence,
  processExiting: Bool,
  registry: ThreadRegistryEvidence,
  jobPolicyAvailable: Bool,
  jobQosCeiling: UInt8,
  realtimeEntitled: Bool,
  scheduler: ThreadSchedulerApplyEvidence
) -> ThreadPolicyWirePlan {
  var steps: [ThreadPolicyWireStep] = [.validateScalarShape]
  guard case .validRealtime = assessThreadRealtimeWire(
    period: period, computation: computation, constraint: constraint)
  else { return ThreadPolicyWirePlan(outcome: .refused(.invalidArgument), steps: steps) }
  steps.append(.resolveOwnThreadHandle)
  return assessValidThreadPolicyWire(
    operation: .setRealtime(
      period: period, computation: computation, constraint: constraint),
    resolution: resolution, processExiting: processExiting, registry: registry,
    jobPolicyAvailable: jobPolicyAvailable, jobQosCeiling: jobQosCeiling,
    realtimeEntitled: realtimeEntitled, scheduler: scheduler, steps: steps)
}

// MARK: - Thread TLS control

public enum ThreadSetTlsBaseWireOutcome: Equatable, Sendable {
  case accepted(UInt64)
  case refused(SyscallErrorCode)
}

/// Evaluate Thread.setTlsBase's scalar lattice. The kernel does not require
/// the value to name mapped memory: it is a raw thread-pointer register
/// value whose meaning belongs to LibTessera and the runtime. Zero is the
/// architectural clearing form. Any other nonzero value must fit the user
/// address range so the register can be carried back to user mode; refusal
/// leaves the old register value unchanged.
public func assessThreadSetTlsBaseWire(
  base: UInt64, userRange: Range<UInt64>
) -> ThreadSetTlsBaseWireOutcome {
  guard base == 0 || userRange.contains(base) else { return .refused(.invalidArgument) }
  return .accepted(base)
}

/// Thread.tlsBase returns the raw saved register bits exactly. In particular
/// the read half performs no user-range revalidation of a value installed by
/// an architecture or boot composition before the current rule existed.
public func assessThreadTlsBaseReadWire(storedBase: UInt64) -> UInt64 {
  storedBase
}
