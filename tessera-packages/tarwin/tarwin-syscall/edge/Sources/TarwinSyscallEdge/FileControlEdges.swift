import TarwinSyscallExact

/// Exact mutable-evidence edges of the File control surface after the fixed
/// operand validation of `FileStreamEdges`: `File.sync`, `File.resize`,
/// `File.allocate`, `File.clone` and `File.lock`, together with the
/// synchronous `File.unlock` release edge and the cancellation race of a
/// waiting lock. These plans bind the ordering a direct trap issuer can
/// observe: capability proofs before completion reservation, the close or
/// replacement race between the provider preflight and the object boundary,
/// clone source resolution after reservation, writeback coherence before any
/// backing mutation, and exactly one completion owner for every submitted
/// operation. Volume internals, lock ordering among several waiters and the
/// filesystem server's wire protocol remain implementation evidence.

/// What one resolution of a File capability proved, in section 9.3.2 order:
/// publication first, then File type, then the operation's required right.
public enum FileControlObjectEvidence: Equatable, Sendable {
  case missing
  case wrongType
  case lackingRights
  case present
}

/// What one resolution of the completion port proved. Zero is not a port
/// capability, but the shared provider preflight deliberately accepts it as
/// the absent-port form; these asynchronous controls refuse it only when the
/// completion reservation needs a real port.
public enum FileControlPortEvidence: Equatable, Sendable {
  case zeroName
  case missing
  case wrongType
  case lackingRights
  case present
}

/// Whether the changed pages of a file mapping were written back before the
/// file was synchronized, resized, allocated over or cloned. A writeback
/// failure means the backing operation must not run on stale bytes.
public enum FileControlCoherenceEvidence: Equatable, Sendable {
  case settled
  case writebackFailed
}

/// Which backing incarnation the exact volume/mount evidence selected after
/// coherence settling. Stale means neither the native mount nor the server
/// mount of that incarnation exists any longer.
public enum FileControlRouteEvidence: Equatable, Sendable {
  case nativeVolume
  case serverVolume
  case stale
}

/// The terminal evidence of one backing control operation. The error payload
/// is the exact low wire error code because the same numeric values are used
/// by the namespace completion subsystem; it is not re-interpreted as a
/// device error name here.
public enum FileControlBackendEvidence: Equatable, Sendable {
  case succeeded
  case failed(UInt32)
}

/// The immediate admission evidence of `File.lock`. `invalid` is the lock
/// table's one invalid bucket, covering both a malformed byte range and a
/// File object destroyed after its capability resolution. A waiting answer is
/// not a completion: the reservation remains owned by the lock table until
/// the grant, cancellation or object teardown publishes exactly one terminal
/// packet.
public enum FileControlLockStartEvidence: Equatable, Sendable {
  case acquired
  case waiting
  case tableFull
  case invalid
}

/// The control operation whose mutable edge is assessed.
public enum FileControlOperation: Equatable, Sendable {
  case sync
  case resize
  case allocate
  case clone
  case lock
}

/// All mutable evidence one control call can consume. Evidence that an
/// operation cannot reach is ignored: clone's source fields matter only to
/// clone, while coherence, route and backend fields are never reached by a
/// lock. Defaults are the successful path so tests can change exactly the
/// evidence under examination.
public struct FileControlMutableEvidence: Equatable, Sendable {
  public var preflightFile: FileControlObjectEvidence = .present
  public var preflightPort: FileControlPortEvidence = .present
  public var preflightSource: FileControlObjectEvidence = .present
  public var preflightSourcePort: FileControlPortEvidence = .present
  public var operationFile: FileControlObjectEvidence = .present
  public var reservationPort: FileControlPortEvidence = .present
  public var reservationHasCapacity = true
  public var operationSource: FileControlObjectEvidence = .present
  public var sourceSameObject = false
  /// Whether `File.allocate`'s punch and zero bits were combined. EX-273
  /// closes the bit vocabulary but deliberately leaves this combination to
  /// data-plane evidence; production answers it after completion reservation,
  /// so it is completion evidence rather than a synchronous malformed-wire
  /// refusal.
  public var allocatePunchZeroCombined = false
  public var settleFile: FileControlCoherenceEvidence = .settled
  public var settleSource: FileControlCoherenceEvidence = .settled
  public var route: FileControlRouteEvidence = .nativeVolume
  public var backend: FileControlBackendEvidence = .succeeded
  public var lockStart: FileControlLockStartEvidence = .acquired

  public init(
    preflightFile: FileControlObjectEvidence = .present,
    preflightPort: FileControlPortEvidence = .present,
    preflightSource: FileControlObjectEvidence = .present,
    preflightSourcePort: FileControlPortEvidence = .present,
    operationFile: FileControlObjectEvidence = .present,
    reservationPort: FileControlPortEvidence = .present,
    reservationHasCapacity: Bool = true,
    operationSource: FileControlObjectEvidence = .present,
    sourceSameObject: Bool = false,
    allocatePunchZeroCombined: Bool = false,
    settleFile: FileControlCoherenceEvidence = .settled,
    settleSource: FileControlCoherenceEvidence = .settled,
    route: FileControlRouteEvidence = .nativeVolume,
    backend: FileControlBackendEvidence = .succeeded,
    lockStart: FileControlLockStartEvidence = .acquired
  ) {
    self.preflightFile = preflightFile
    self.preflightPort = preflightPort
    self.preflightSource = preflightSource
    self.preflightSourcePort = preflightSourcePort
    self.operationFile = operationFile
    self.reservationPort = reservationPort
    self.reservationHasCapacity = reservationHasCapacity
    self.operationSource = operationSource
    self.sourceSameObject = sourceSameObject
    self.allocatePunchZeroCombined = allocatePunchZeroCombined
    self.settleFile = settleFile
    self.settleSource = settleSource
    self.route = route
    self.backend = backend
    self.lockStart = lockStart
  }
}

/// One synchronous completion result. The error is the exact low wire error
/// code of the completion, before the subsystem is packed beside it.
public enum FileControlCompletion: Equatable, Sendable {
  case success
  case failed(UInt32)
}

/// What terminal ownership a successful submission established. Immediate
/// controls have already run to their end inside the call, but their result
/// is still carried by the reserved completion. A waiting lock instead keeps
/// that reservation pending in the file lock table.
public enum FileControlTerminalOwnership: Equatable, Sendable {
  case completion(FileControlCompletion)
  case pendingLock
}

/// The externally visible submission result of a File control call.
public enum FileControlSubmissionOutcome: Equatable, Sendable {
  /// The call refused before completion reservation. No operation exists and
  /// no completion will arrive.
  case refused(SyscallErrorCode)
  /// The call owns exactly one completion outcome, either already finished
  /// inside the call or pending as a lock wait.
  case submitted(FileControlTerminalOwnership)
}

/// The ordered mutable-evidence edges of one control call.
public enum FileControlStep: Equatable, Sendable {
  /// Provider preflight: prove the destination File capability before any
  /// completion port or backing state is examined.
  case preflightFileResolution
  /// Provider preflight: prove the completion port immediately after the
  /// destination capability.
  case preflightPortResolution
  /// Clone preflight: prove the source File capability after the destination
  /// and port preflight. Handle names are not object identity here.
  case preflightCloneSourceResolution
  /// Clone preflight's second port resolution, repeated because the source
  /// preflight is itself a file-plus-port capability edge.
  case preflightClonePortResolution
  /// The object boundary resolves the destination again. This is the close
  /// or replacement race edge after the provider preflight.
  case operationFileResolution
  /// Re-resolve the port and reserve bounded completion capacity. This is
  /// the ownership boundary: before it every refusal is synchronous, after
  /// it every immediate outcome is completion evidence.
  case reserveCompletion
  /// Validate the control combination that fixed wire validation deliberately
  /// did not flatten into a scalar vocabulary: allocate's mutually exclusive
  /// punch-plus-zero pair. Because this edge follows reservation, refusal is
  /// completion evidence rather than a submission error.
  case validateControlCombination
  /// Clone resolves its source again only after the reservation exists, so
  /// a close race in that window is reported as the operation's completion.
  case operationCloneSourceResolution
  /// Compare object identity rather than handle numbers. Two different
  /// names of one duplicated File are still the forbidden same-object clone.
  case compareCloneObjectIdentity
  /// Admit, deny or enqueue a file lock inside the file lock table. This
  /// operation precedes all coherence and backing-volume evidence.
  case admitFileLock
  /// Write back changed file mappings before synchronizing or mutating the
  /// file. Clone settles source mappings after destination mappings.
  case settleChangedMappings
  /// Select the exact native or server backing incarnation of the volume and
  /// mount epoch; a stale incarnation is InvalidHandle completion evidence.
  case selectBackingRoute
  /// Perform the backing synchronization, resize, allocation or clone. The
  /// backend error is terminal completion evidence rather than a submission
  /// refusal because the reservation already exists.
  case performControlOperation
  /// Finish the reserved completion exactly once after the backend's last
  /// use of operation state.
  case publishCompletion
  /// A waiting lock keeps the reserved completion in the file lock table;
  /// no packet exists yet and later grant or cancellation owns it.
  case leaveCompletionPending
}

public struct FileControlPlan: Equatable, Sendable {
  public var outcome: FileControlSubmissionOutcome
  public var steps: [FileControlStep]

  public init(outcome: FileControlSubmissionOutcome, steps: [FileControlStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

func fileControlObjectError(
  _ evidence: FileControlObjectEvidence
) -> SyscallErrorCode? {
  switch evidence {
  case .missing: .invalidHandle
  case .wrongType: .wrongType
  case .lackingRights: .accessDenied
  case .present: nil
  }
}

func fileControlPortError(
  _ evidence: FileControlPortEvidence
) -> SyscallErrorCode? {
  switch evidence {
  case .zeroName, .missing: .invalidHandle
  case .wrongType: .wrongType
  case .lackingRights: .accessDenied
  case .present: nil
  }
}

/// The provider's preflight port proof: zero is the accepted absent-port
/// form there. Only `reserve` turns it into InvalidHandle for an operation
/// that must publish a completion.
func fileControlPreflightPortError(
  _ evidence: FileControlPortEvidence
) -> SyscallErrorCode? {
  evidence == .zeroName ? nil : fileControlPortError(evidence)
}

func fileControlRawObjectError(_ evidence: FileControlObjectEvidence) -> UInt32? {
  fileControlObjectError(evidence)?.rawValue
}

/// Evaluate the mutable edge of `File.sync`, `File.resize`,
/// `File.allocate`, `File.clone` or `File.lock` after all fixed operand
/// validation has already accepted the call. The distinction between the
/// preflight and operation evidence inputs is the close/replacement race:
/// both may succeed independently, and the later operation resolution is the
/// one the backing boundary actually uses.
public func assessFileControlWire(
  operation: FileControlOperation,
  evidence: FileControlMutableEvidence
) -> FileControlPlan {
  var steps: [FileControlStep] = [.preflightFileResolution]
  func refused(_ error: SyscallErrorCode) -> FileControlPlan {
    FileControlPlan(outcome: .refused(error), steps: steps)
  }
  func submitted(_ terminal: FileControlTerminalOwnership) -> FileControlPlan {
    FileControlPlan(outcome: .submitted(terminal), steps: steps)
  }
  func completion(_ completion: FileControlCompletion) -> FileControlPlan {
    steps.append(.publishCompletion)
    return submitted(.completion(completion))
  }

  if let error = fileControlObjectError(evidence.preflightFile) { return refused(error) }
  steps.append(.preflightPortResolution)
  if let error = fileControlPreflightPortError(evidence.preflightPort) { return refused(error) }

  if operation == .clone {
    steps.append(.preflightCloneSourceResolution)
    if let error = fileControlObjectError(evidence.preflightSource) { return refused(error) }
    steps.append(.preflightClonePortResolution)
    if let error = fileControlPreflightPortError(evidence.preflightSourcePort) { return refused(error) }
  }

  steps.append(.operationFileResolution)
  if let error = fileControlObjectError(evidence.operationFile) { return refused(error) }

  steps.append(.reserveCompletion)
  if let error = fileControlPortError(evidence.reservationPort) { return refused(error) }
  guard evidence.reservationHasCapacity else { return refused(.quotaExceeded) }

  if operation == .allocate {
    steps.append(.validateControlCombination)
    guard !evidence.allocatePunchZeroCombined else {
      return completion(.failed(SyscallErrorCode.invalidArgument.rawValue))
    }
  }

  if operation == .lock {
    steps.append(.admitFileLock)
    switch evidence.lockStart {
    case .acquired:
      return completion(.success)
    case .waiting:
      steps.append(.leaveCompletionPending)
      return submitted(.pendingLock)
    case .tableFull:
      // FileCode.limit and the fixed-storage OutOfMemory wire value are both
      // 30; the completion carries that exact low error code.
      return completion(.failed(SyscallErrorCode.outOfMemory.rawValue))
    case .invalid:
      return completion(.failed(SyscallErrorCode.invalidArgument.rawValue))
    }
  }

  if operation == .clone {
    steps.append(.operationCloneSourceResolution)
    if let error = fileControlRawObjectError(evidence.operationSource) {
      return completion(.failed(error))
    }
    steps.append(.compareCloneObjectIdentity)
    guard !evidence.sourceSameObject else {
      return completion(.failed(SyscallErrorCode.invalidArgument.rawValue))
    }
  }

  steps.append(.settleChangedMappings)
  guard evidence.settleFile == .settled
    && (operation != .clone || evidence.settleSource == .settled)
  else {
    // FileCode.ioFailed is wire error 70 in the namespace completion
    // subsystem. Keep the raw number here rather than renaming it as a
    // device-lost syscall error.
    return completion(.failed(70))
  }

  steps.append(.selectBackingRoute)
  guard evidence.route != .stale else {
    return completion(.failed(SyscallErrorCode.invalidHandle.rawValue))
  }

  steps.append(.performControlOperation)
  switch evidence.backend {
  case .succeeded:
    return completion(.success)
  case .failed(let error):
    return completion(.failed(error))
  }
}

// MARK: - File.unlock

/// Whether the exact File view produced by unlock's second capability
/// resolution still names a live object record when the lock table is
/// reached. Destruction in that narrow window is the stale-object boundary:
/// it is InvalidArgument, distinct from the fresh handle/type/right proof
/// whose errors precede it.
public enum FileUnlockObjectRace: Equatable, Sendable {
  case sameObject
  case staleObject
}

/// The lock-table evidence of one `File.unlock`. Releasing a File that never
/// locked is a successful no-op, while splitting the surviving ranges can
/// exhaust the fixed segment table. `awakenedWaiters` counts waiters whose
/// reservations were finished inside the same file-lock-table serialization;
/// it is evidence of completion ownership, not a tunable limit.
public enum FileUnlockEvidence: Equatable, Sendable {
  case released(awakenedWaiters: Int)
  case malformedRange
  case segmentTableFull
}

/// The externally visible outcome of synchronous `File.unlock`.
public enum FileUnlockOutcome: Equatable, Sendable {
  case released(awakenedWaiters: Int)
  case refused(SyscallErrorCode)
}

public enum FileUnlockStep: Equatable, Sendable {
  case preflightFileResolution
  case operationFileResolution
  case mutateLockTable
  case finishAwakenedWaiters
}

public struct FileUnlockPlan: Equatable, Sendable {
  public var outcome: FileUnlockOutcome
  public var steps: [FileUnlockStep]

  public init(outcome: FileUnlockOutcome, steps: [FileUnlockStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate `File.unlock`'s synchronous mutable edge. Unlock has no
/// completion port of its own, but a successful release can grant waiting
/// locks; those waiters' already-reserved completions are finished inside
/// the same lock-table edge before the unlock call returns.
public func assessFileUnlockWire(
  preflightFile: FileControlObjectEvidence,
  operationFile: FileControlObjectEvidence,
  operationObject: FileUnlockObjectRace,
  unlock: FileUnlockEvidence
) -> FileUnlockPlan {
  var steps: [FileUnlockStep] = [.preflightFileResolution]
  func finish(_ outcome: FileUnlockOutcome) -> FileUnlockPlan {
    FileUnlockPlan(outcome: outcome, steps: steps)
  }
  if let error = fileControlObjectError(preflightFile) { return finish(.refused(error)) }
  steps.append(.operationFileResolution)
  if let error = fileControlObjectError(operationFile) { return finish(.refused(error)) }
  guard operationObject == .sameObject else { return finish(.refused(.invalidArgument)) }

  steps.append(.mutateLockTable)
  switch unlock {
  case .malformedRange:
    return finish(.refused(.invalidArgument))
  case .segmentTableFull:
    return finish(.refused(.quotaExceeded))
  case .released(let awakenedWaiters):
    if awakenedWaiters != 0 { steps.append(.finishAwakenedWaiters) }
    return finish(.released(awakenedWaiters: awakenedWaiters))
  }
}

// MARK: - Waiting File.lock cancellation

/// The exact race `Port.cancel` finds for a waiting file lock. Absent means
/// no pending registration matches the object, port and operation tuple. If
/// cancellation and grant meet, the lock table's serialized ticket decides
/// which one owns the already-reserved completion.
public enum FileLockCancellationRace: Equatable, Sendable {
  case absent
  case cancellationWon
  case grantWon
}

public enum FileLockCancellationOutcome: Equatable, Sendable {
  /// No matching waiting lock existed; `Port.cancel` keeps scanning other
  /// operations and counts nothing here.
  case notFound
  /// The reservation was finished exactly once with Cancelled.
  case completedCancelled
  /// The grant had already won the ticket race, so the reservation was
  /// finished exactly once with success rather than Cancelled.
  case completedSuccess
}

public enum FileLockCancellationStep: Equatable, Sendable {
  case findExactWaitingRegistration
  case claimLockTicketRace
  case finishReservedCompletion
}

public struct FileLockCancellationPlan: Equatable, Sendable {
  public var outcome: FileLockCancellationOutcome
  public var steps: [FileLockCancellationStep]

  public init(outcome: FileLockCancellationOutcome, steps: [FileLockCancellationStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate cancellation of exactly one waiting `File.lock`. Matching is by
/// the file object, destination port and operation ticket, never by the
/// numeric handle alone; hash collisions or unrelated waits are absent
/// evidence. The completion is reserved before either grant or cancellation
/// can win, so neither path allocates nor can fail to publish its terminal
/// outcome.
public func assessFileLockCancellationWire(
  race: FileLockCancellationRace
) -> FileLockCancellationPlan {
  var steps: [FileLockCancellationStep] = [.findExactWaitingRegistration]
  func finish(_ outcome: FileLockCancellationOutcome) -> FileLockCancellationPlan {
    FileLockCancellationPlan(outcome: outcome, steps: steps)
  }
  guard race != .absent else { return finish(.notFound) }
  steps.append(.claimLockTicketRace)
  steps.append(.finishReservedCompletion)
  switch race {
  case .cancellationWon: return finish(.completedCancelled)
  case .grantWon: return finish(.completedSuccess)
  case .absent:
    // The guard above is the complete absent edge; this branch exists only
    // because Swift requires the enumeration to be exhaustive here.
    return finish(.notFound)
  }
}
