import TarwinSyscallExact

/// Independent mutable-evidence oracle for the Launcher's private process
/// creation and start calls. EX-285 decides whether the fixed options record
/// is well formed; this file models what happens after that input meets the
/// mutable object, task, loader and handle-table evidence: the resource/job
/// preflight before user memory is copied, republication after the copy,
/// exact object rights, image preparation, process and suspended-main-thread
/// construction, bootstrap movement, total rollback and the single start
/// notification. Those machines remain implementation evidence and enter the
/// oracle only through the explicit evidence values below.

private func processCreationResolutionRefusal(
  _ resolution: TaskHandleResolutionEvidence
) -> SyscallErrorCode? {
  switch resolution {
  case .missing: .invalidHandle
  case .wrongType: .wrongType
  case .lackingRights: .accessDenied
  case .present: nil
  }
}

// MARK: - Process.create evidence

/// The machine's image-preparation answer. A ready image carries only the
/// facts visible to the creation transaction: the entitlement word declared
/// by the signed executable and the system-call range the loader recorded.
/// Address-space and storage ownership are internal implementation evidence;
/// rollback behavior is represented by the plan steps instead.
public enum ProcessImagePreparationEvidence: Equatable, Sendable {
  case ready(executableEntitlements: UInt64, systemCallRange: Range<UInt64>?)
  case invalidArgument
  case notFound
  case accessDenied
  case outOfMemory

  public var refusal: SyscallErrorCode? {
    switch self {
    case .ready: nil
    case .invalidArgument: .invalidArgument
    case .notFound: .notFound
    case .accessDenied: .accessDenied
    case .outOfMemory: .outOfMemory
    }
  }
}

/// Construction of the process object and its registration in the selected
/// job. `jobRefused` covers a killed or policy-full job and object-header
/// construction refusal after job evidence; `poolExhausted` is the fixed
/// task-space population or koid supply. Both are machine state, not user
/// wire contents, but they have different wire errors.
public enum ProcessObjectMintEvidence: Equatable, Sendable {
  case minted(processKoid: UInt64)
  case poolExhausted
  case jobRefused
}

/// Minting the main thread object before its machine context exists.
public enum ProcessMainThreadMintEvidence: Equatable, Sendable {
  case minted(threadKoid: UInt64)
  case ownerTerminated
  case unavailable
}

/// Architecture/memory preparation of the suspended main thread.
public enum ProcessMainThreadPreparationEvidence: Equatable, Sendable {
  case ready
  case invalidArgument
  case outOfMemory
}

/// Admission of the prepared thread into the process/job registries.
public enum ProcessMainThreadAdmissionEvidence: Equatable, Sendable {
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

/// Installation of the moved bootstrap channel as the child's initial handle.
public enum ProcessBootstrapChildInstallationEvidence: Equatable, Sendable {
  case installed
  case refused
}

/// Installation of the new process capability in the Launcher's table.
public enum ProcessCallerHandleInstallationEvidence: Equatable, Sendable {
  case installed(name: UInt64)
  case refused
}

/// The atomic removal of the caller's bootstrap handle at commit. The
/// production table reports every loss of this second resolution uniformly;
/// the creation wire therefore maps it to InvalidHandle rather than exposing
/// a salt, object or rights detail.
public enum ProcessBootstrapTakeEvidence: Equatable, Sendable {
  case taken
  case lost
}

/// The result of cancelling the main thread's admission while the caller-side
/// commit is rolled back. Child-side bootstrap rollback occurs under the
/// child's locks and necessarily cancels the just-added join. Caller-side
/// commit rollback does not hold those locks, so a concurrent termination path
/// may already have removed the thread. In that case the ordinary termination
/// path has also discarded machine state; this oracle must not invent a second
/// discard edge.
public enum ProcessMainThreadJoinCancellationEvidence: Equatable, Sendable {
  case canceled
  case alreadyCanceledOrTerminated
}

/// All mutable evidence needed after the syscall's register words have their
/// ordinary arity. The valid default is deliberately explicit in tests: a
/// caller must state every piece of machine evidence that permits creation.
public struct ProcessCreationControlEvidence: Equatable, Sendable {
  public var admissionLaunch: TaskHandleResolutionEvidence
  public var admissionJob: TaskHandleResolutionEvidence
  public var operand: ProcessCreateWireAssessment
  public var publicationLaunch: TaskHandleResolutionEvidence
  public var publicationJob: TaskHandleResolutionEvidence
  public var bootstrap: TaskHandleResolutionEvidence
  public var threadSpaceBound: Bool
  public var executable: TaskHandleResolutionEvidence
  public var image: ProcessImagePreparationEvidence
  public var processMint: ProcessObjectMintEvidence
  public var threadMint: ProcessMainThreadMintEvidence
  public var threadPreparation: ProcessMainThreadPreparationEvidence
  public var threadAdmission: ProcessMainThreadAdmissionEvidence
  public var childBootstrapInstallation: ProcessBootstrapChildInstallationEvidence
  public var callerProcessInstallation: ProcessCallerHandleInstallationEvidence
  public var bootstrapTake: ProcessBootstrapTakeEvidence
  public var callerRollbackJoinCancellation: ProcessMainThreadJoinCancellationEvidence
  /// The job policy's current QoS ceiling when one is available. Nil models
  /// stale policy evidence; the creation boundary then uses its ordinary
  /// default class rather than manufacturing a tighter ceiling.
  public var jobMaximumQos: UInt8?

  public init(
    admissionLaunch: TaskHandleResolutionEvidence,
    admissionJob: TaskHandleResolutionEvidence,
    operand: ProcessCreateWireAssessment,
    publicationLaunch: TaskHandleResolutionEvidence,
    publicationJob: TaskHandleResolutionEvidence,
    bootstrap: TaskHandleResolutionEvidence,
    threadSpaceBound: Bool,
    executable: TaskHandleResolutionEvidence,
    image: ProcessImagePreparationEvidence,
    processMint: ProcessObjectMintEvidence,
    threadMint: ProcessMainThreadMintEvidence,
    threadPreparation: ProcessMainThreadPreparationEvidence,
    threadAdmission: ProcessMainThreadAdmissionEvidence,
    childBootstrapInstallation: ProcessBootstrapChildInstallationEvidence,
    callerProcessInstallation: ProcessCallerHandleInstallationEvidence,
    bootstrapTake: ProcessBootstrapTakeEvidence,
    callerRollbackJoinCancellation: ProcessMainThreadJoinCancellationEvidence,
    jobMaximumQos: UInt8?
  ) {
    self.admissionLaunch = admissionLaunch
    self.admissionJob = admissionJob
    self.operand = operand
    self.publicationLaunch = publicationLaunch
    self.publicationJob = publicationJob
    self.bootstrap = bootstrap
    self.threadSpaceBound = threadSpaceBound
    self.executable = executable
    self.image = image
    self.processMint = processMint
    self.threadMint = threadMint
    self.threadPreparation = threadPreparation
    self.threadAdmission = threadAdmission
    self.childBootstrapInstallation = childBootstrapInstallation
    self.callerProcessInstallation = callerProcessInstallation
    self.bootstrapTake = bootstrapTake
    self.callerRollbackJoinCancellation = callerRollbackJoinCancellation
    self.jobMaximumQos = jobMaximumQos
  }
}

/// The launch identity a creation publishes into the child. The executable
/// and bootstrap handle fields of the options record are transaction inputs,
/// not identity, so they are deliberately absent here.
public struct ProcessCreationIdentityWireFacts: Equatable, Sendable {
  public var appID: UInt64
  public var team: UInt64
  public var signingSource: UInt32
  public var developerMode: Bool
  public var isMain: Bool

  public init(
    appID: UInt64, team: UInt64, signingSource: UInt32,
    developerMode: Bool, isMain: Bool
  ) {
    self.appID = appID
    self.team = team
    self.signingSource = signingSource
    self.developerMode = developerMode
    self.isMain = isMain
  }

  public init(options: ProcessCreateOptionsFacts) {
    self.init(
      appID: options.appID, team: options.team,
      signingSource: options.signingSource,
      developerMode: options.developerMode, isMain: options.isMain)
  }
}

/// The user-visible and object-visible facts of one successful creation.
public struct ProcessCreationWireSuccess: Equatable, Sendable {
  public var handle: UInt64
  public var processKoid: UInt64
  public var mainThreadKoid: UInt64
  public var identity: ProcessCreationIdentityWireFacts
  /// The entitlement term stored with the process: the Launcher's derived
  /// request intersected with what the signed executable declares. Job
  /// ceilings are applied whenever that stored word is used; they are not
  /// destructively copied into it here.
  public var admittedEntitlements: UInt64
  public var systemCallRange: Range<UInt64>?
  /// The main thread's admitted initial QoS after the job ceiling. The
  /// creation contract's ordinary class is 2 unless the ceiling is lower.
  public var initialQos: UInt8

  public init(
    handle: UInt64, processKoid: UInt64, mainThreadKoid: UInt64,
    identity: ProcessCreationIdentityWireFacts, admittedEntitlements: UInt64,
    systemCallRange: Range<UInt64>?, initialQos: UInt8
  ) {
    self.handle = handle
    self.processKoid = processKoid
    self.mainThreadKoid = mainThreadKoid
    self.identity = identity
    self.admittedEntitlements = admittedEntitlements
    self.systemCallRange = systemCallRange
    self.initialQos = initialQos
  }
}

public enum ProcessCreationControlWireOutcome: Equatable, Sendable {
  case created(ProcessCreationWireSuccess)
  case refused(SyscallErrorCode)
}

public enum ProcessCreationControlWireStep: Equatable, Sendable {
  case proveLaunchAtAdmission
  case proveJobAtAdmission
  case validateAndCopyOptions
  case reproveLaunch
  case republishJobHandle
  case resolveBootstrapChannel
  case inspectThreadSpace
  case resolveExecutableNode
  case prepareProcessImage
  case mintProcessObject
  case discardProcessImage
  case mintMainThread
  case prepareMainThread
  case unmintMainThread
  case publishProcessIdentity
  case admitMainThread
  case installBootstrapInChild
  case installProcessHandleInCaller
  case takeBootstrapFromCaller
  case closeInstalledProcessHandle
  case cancelMainThreadJoin
  case discardMainThread
  case terminateChildProcess
}

public struct ProcessCreationControlWirePlan: Equatable, Sendable {
  public var outcome: ProcessCreationControlWireOutcome
  public var steps: [ProcessCreationControlWireStep]

  public init(
    outcome: ProcessCreationControlWireOutcome,
    steps: [ProcessCreationControlWireStep]
  ) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate Process.create's complete transaction. The first Launch resource
/// and job proofs deliberately occur before the fixed options copy: copying
/// is user-memory access and the authority checks are not. The copy is then
/// frozen, while every mutable capability used by construction is resolved
/// again at its use edge. No caller state changes before the final commit;
/// construction failure terminates the partially made child, which releases
/// the image, storage, bootstrap installation and registrations through the
/// ordinary process teardown path.
public func assessProcessCreationControlWire(
  evidence: ProcessCreationControlEvidence
) -> ProcessCreationControlWirePlan {
  var steps: [ProcessCreationControlWireStep] = []
  func refuse(_ error: SyscallErrorCode) -> ProcessCreationControlWirePlan {
    ProcessCreationControlWirePlan(outcome: .refused(error), steps: steps)
  }
  func resolve(
    _ resolution: TaskHandleResolutionEvidence, append step: ProcessCreationControlWireStep
  ) -> SyscallErrorCode? {
    steps.append(step)
    return processCreationResolutionRefusal(resolution)
  }

  if let error = resolve(evidence.admissionLaunch, append: .proveLaunchAtAdmission) {
    return refuse(error)
  }
  if let error = resolve(evidence.admissionJob, append: .proveJobAtAdmission) {
    return refuse(error)
  }

  steps.append(.validateAndCopyOptions)
  guard case .valid(let options) = evidence.operand else {
    return refuse(.invalidArgument)
  }

  if let error = resolve(evidence.publicationLaunch, append: .reproveLaunch) {
    return refuse(error)
  }
  if let error = resolve(evidence.publicationJob, append: .republishJobHandle) {
    return refuse(error)
  }
  if let error = resolve(evidence.bootstrap, append: .resolveBootstrapChannel) {
    return refuse(error)
  }

  steps.append(.inspectThreadSpace)
  guard evidence.threadSpaceBound else { return refuse(.outOfMemory) }

  if let error = resolve(evidence.executable, append: .resolveExecutableNode) {
    return refuse(error)
  }

  steps.append(.prepareProcessImage)
  guard case .ready(let executableEntitlements, let systemCallRange) = evidence.image else {
    return refuse(evidence.image.refusal ?? .internal)
  }

  steps.append(.mintProcessObject)
  guard case .minted(let processKoid) = evidence.processMint else {
    steps.append(.discardProcessImage)
    return refuse(evidence.processMint == .poolExhausted ? .outOfMemory : .quotaExceeded)
  }

  steps.append(.mintMainThread)
  guard case .minted(let mainThreadKoid) = evidence.threadMint else {
    steps.append(.terminateChildProcess)
    return refuse(evidence.threadMint == .ownerTerminated ? .badState : .outOfMemory)
  }

  steps.append(.prepareMainThread)
  guard evidence.threadPreparation == .ready else {
    steps.append(.unmintMainThread)
    steps.append(.terminateChildProcess)
    return refuse(
      evidence.threadPreparation == .invalidArgument ? .invalidArgument : .outOfMemory)
  }

  steps.append(.publishProcessIdentity)
  steps.append(.admitMainThread)
  guard evidence.threadAdmission == .added else {
    steps.append(.discardMainThread)
    steps.append(.terminateChildProcess)
    return refuse(evidence.threadAdmission.refusal ?? .internal)
  }

  steps.append(.installBootstrapInChild)
  guard evidence.childBootstrapInstallation == .installed else {
    steps.append(.cancelMainThreadJoin)
    steps.append(.discardMainThread)
    steps.append(.terminateChildProcess)
    return refuse(.quotaExceeded)
  }

  steps.append(.installProcessHandleInCaller)
  guard case .installed(let handle) = evidence.callerProcessInstallation else {
    steps.append(.cancelMainThreadJoin)
    if evidence.callerRollbackJoinCancellation == .canceled {
      steps.append(.discardMainThread)
    }
    steps.append(.terminateChildProcess)
    return refuse(.quotaExceeded)
  }

  steps.append(.takeBootstrapFromCaller)
  guard evidence.bootstrapTake == .taken else {
    steps.append(.closeInstalledProcessHandle)
    steps.append(.cancelMainThreadJoin)
    if evidence.callerRollbackJoinCancellation == .canceled {
      steps.append(.discardMainThread)
    }
    steps.append(.terminateChildProcess)
    return refuse(.invalidHandle)
  }

  let ceiling = evidence.jobMaximumQos ?? 2
  let success = ProcessCreationWireSuccess(
    handle: handle, processKoid: processKoid, mainThreadKoid: mainThreadKoid,
    identity: ProcessCreationIdentityWireFacts(options: options),
    admittedEntitlements: options.entitlements & executableEntitlements,
    systemCallRange: systemCallRange, initialQos: min(2, ceiling))
  return ProcessCreationControlWirePlan(outcome: .created(success), steps: steps)
}

// MARK: - Process.start

/// The target facts visible after exact Process type and Manage authority.
/// A foreign process object is distinguishable internally from a registered
/// process whose first start is impossible; the wire keeps that distinction
/// because the production registry boundary reports it as WrongType while
/// every registered nonstartable state is BadState.
public enum ProcessStartTargetEvidence: Equatable, Sendable {
  case foreignObject
  case missingMainThread
  case alreadyStartedOrLifecycleChanged
  case returnGateTerminated
  case startable(mainThreadKoid: UInt64)
}

public enum ProcessStartControlWireOutcome: Equatable, Sendable {
  case started(mainThreadKoid: UInt64)
  case refused(SyscallErrorCode)
}

public enum ProcessStartControlWireStep: Equatable, Sendable {
  case resolveProcessHandle
  case inspectProcessRegistrationAndLifecycle
  case publishMainThreadStart
  case notifyScheduler
}

public struct ProcessStartControlWirePlan: Equatable, Sendable {
  public var outcome: ProcessStartControlWireOutcome
  public var steps: [ProcessStartControlWireStep]

  public init(
    outcome: ProcessStartControlWireOutcome,
    steps: [ProcessStartControlWireStep]
  ) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate Process.start. Exact object authority precedes registry and
/// lifecycle evidence. Only a registered process in its created phase with
/// an armed main thread and no terminating return gate starts; the scheduler
/// is notified only after that state transition has been published, so a
/// repeated or refused call cannot produce a second dispatch edge.
public func assessProcessStartControlWire(
  resolution: TaskHandleResolutionEvidence,
  target: ProcessStartTargetEvidence
) -> ProcessStartControlWirePlan {
  var steps: [ProcessStartControlWireStep] = [.resolveProcessHandle]
  if let error = processCreationResolutionRefusal(resolution) {
    return ProcessStartControlWirePlan(outcome: .refused(error), steps: steps)
  }
  steps.append(.inspectProcessRegistrationAndLifecycle)
  guard case .startable(let mainThreadKoid) = target else {
    let error: SyscallErrorCode = target == .foreignObject ? .wrongType : .badState
    return ProcessStartControlWirePlan(outcome: .refused(error), steps: steps)
  }
  steps.append(.publishMainThreadStart)
  steps.append(.notifyScheduler)
  return ProcessStartControlWirePlan(
    outcome: .started(mainThreadKoid: mainThreadKoid), steps: steps)
}
