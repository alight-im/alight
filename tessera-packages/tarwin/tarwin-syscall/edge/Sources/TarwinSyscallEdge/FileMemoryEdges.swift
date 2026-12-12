import TarwinSyscallExact

/// Exact mutable-evidence edges of `File.readMemory`, positional
/// `File.writeMemory` and the atomic-append form of `File.writeMemory` whose
/// file offset is `UInt64.max`, together with the synchronous `File.info`
/// record edge. These plans bind what a direct trap issuer can observe after
/// the fixed file wire shape has been accepted: the file capability is proved
/// before the memory object, the memory interval's own arithmetic overflow is
/// malformed before object evidence, the memory pin is held across completion
/// reservation and backing transfer, reservation is the ownership boundary,
/// changed mappings are settled before any backing incarnation is selected,
/// memory-object copy failure is OutOfRange rather than user-memory
/// InvalidArgument, and every submitted transfer publishes exactly one
/// completion before its memory pin is released. Filesystem layout, pager
/// behaviour and server wire batching remain implementation evidence.

/// The memory-object data-plane operation whose mutable edge is assessed.
/// Append is the write wire fact `offset == UInt64.max`, not separate mutable
/// evidence.
public enum FileMemoryOperation: Equatable, Sendable {
  case read
  case write
  case appendWrite
}

/// What one resolution of the memory object proved, in section 9.3.2 order:
/// publication first, then Memory type, then the direction's required right.
/// `File.writeMemory` reads the object and therefore needs Read on it;
/// `File.readMemory` writes it and therefore needs Write.
public enum FileMemoryObjectEvidence: Equatable, Sendable {
  case missing
  case wrongType
  case lackingRights
  case present
}

/// Write end-range evidence after the transfer length is known. Native TRFS
/// proves a nonzero positional or append end before the memory producer runs;
/// a server positional write proves its whole range before the first wire
/// piece, while a server append necessarily gathers its single payload before
/// the server can prove the end position.
public enum FileMemoryPositionEvidence: Equatable, Sendable {
  case inRange
  case outOfRange
}

/// Server-volume atomic-append evidence for the memory-object form. The whole
/// payload must fit the mount's atomic transfer staging before even its first
/// byte is copied out of the memory object; it is then gathered completely
/// before the one server write can publish it.
public enum FileMemoryAppendEvidence: Equatable, Sendable {
  case withinAtomicCapacity
  case exceedsAtomicCapacity
  case gatherFailed
}

/// Whether a transfer failure came from accessing the memory object or from
/// the backing filesystem/server. Memory-object access failure is OutOfRange:
/// the span either lies outside the object or its backing could not be
/// provided. Backing failure carries the exact low namespace wire error.
public enum FileMemoryTransferFailureSource: Equatable, Sendable {
  case memoryObject
  case backing
}

/// One memory-data transfer failure. `bytesBeforeFailure` counts bytes whose
/// server positional writes had already succeeded. Reads never turn those
/// bytes into success, and native positional writes commit through one
/// transaction result rather than exposing a partial prefix on failure.
public struct FileMemoryTransferFailure: Equatable, Sendable {
  public var error: UInt32
  public var bytesBeforeFailure: UInt64
  public var source: FileMemoryTransferFailureSource

  public init(
    error: UInt32, bytesBeforeFailure: UInt64 = 0,
    source: FileMemoryTransferFailureSource = .backing
  ) {
    self.error = error
    self.bytesBeforeFailure = bytesBeforeFailure
    self.source = source
  }
}

/// Terminal transfer evidence after capability, geometry and backing-shape
/// edges have passed. `short` is a successful backing short transfer, not an
/// error: its byte count is the operation's answer.
public enum FileMemoryTransferEvidence: Equatable, Sendable {
  case completed
  case short(UInt64)
  case failed(FileMemoryTransferFailure)
}

/// All mutable evidence one memory-object data-plane call can consume.
/// Defaults are the successful one-byte native path so tests change exactly
/// the evidence under examination.
public struct FileMemoryMutableEvidence: Equatable, Sendable {
  public var preflightFile: FileControlObjectEvidence = .present
  public var preflightPort: FileControlPortEvidence = .present
  public var operationFile: FileControlObjectEvidence = .present
  /// Whether `memoryOffset + length` overflows UInt64. Production evaluates
  /// this before resolving the memory object or reserving a completion.
  public var memoryIntervalOverflows = false
  public var memoryObject: FileMemoryObjectEvidence = .present
  public var reservationPort: FileControlPortEvidence = .present
  public var reservationHasCapacity = true
  public var settleFile: FileControlCoherenceEvidence = .settled
  public var route: FileControlRouteEvidence = .nativeVolume
  public var requestedBytes: UInt64 = 1
  /// Native write interfaces take a machine signed byte count. Server wire
  /// transfers are UInt64-length pieces and have no such edge of their own.
  public var lengthBeyondIntMax = false
  public var position: FileMemoryPositionEvidence = .inRange
  public var append: FileMemoryAppendEvidence = .withinAtomicCapacity
  public var transfer: FileMemoryTransferEvidence = .completed

  public init(
    preflightFile: FileControlObjectEvidence = .present,
    preflightPort: FileControlPortEvidence = .present,
    operationFile: FileControlObjectEvidence = .present,
    memoryIntervalOverflows: Bool = false,
    memoryObject: FileMemoryObjectEvidence = .present,
    reservationPort: FileControlPortEvidence = .present,
    reservationHasCapacity: Bool = true,
    settleFile: FileControlCoherenceEvidence = .settled,
    route: FileControlRouteEvidence = .nativeVolume,
    requestedBytes: UInt64 = 1,
    lengthBeyondIntMax: Bool = false,
    position: FileMemoryPositionEvidence = .inRange,
    append: FileMemoryAppendEvidence = .withinAtomicCapacity,
    transfer: FileMemoryTransferEvidence = .completed
  ) {
    self.preflightFile = preflightFile
    self.preflightPort = preflightPort
    self.operationFile = operationFile
    self.memoryIntervalOverflows = memoryIntervalOverflows
    self.memoryObject = memoryObject
    self.reservationPort = reservationPort
    self.reservationHasCapacity = reservationHasCapacity
    self.settleFile = settleFile
    self.route = route
    self.requestedBytes = requestedBytes
    self.lengthBeyondIntMax = lengthBeyondIntMax
    self.position = position
    self.append = append
    self.transfer = transfer
  }
}

/// The completion payload of a submitted memory-object transfer. The count is
/// the exact result0 byte count; the error is the exact low wire error code
/// before its subsystem is packed beside it.
public enum FileMemoryCompletion: Equatable, Sendable {
  case transferred(UInt64)
  case failed(UInt32)
}

/// The externally visible submission result of a memory-object data-plane
/// call.
public enum FileMemorySubmissionOutcome: Equatable, Sendable {
  /// The call refused before completion reservation. No operation exists and
  /// no completion will arrive.
  case refused(SyscallErrorCode)
  /// The call owns exactly one completion, already finished inside the call.
  case submitted(FileMemoryCompletion)
}

/// The ordered mutable-evidence edges of one memory-object data-plane call.
public enum FileMemoryStep: Equatable, Sendable {
  /// Provider preflight: prove the File capability before the completion
  /// port and before memory-object evidence.
  case preflightFileResolution
  /// Provider preflight: prove the completion port. Zero passes here as the
  /// absent-port form and is refused only by reservation.
  case preflightPortResolution
  /// The object boundary resolves the file again with the operation's exact
  /// Read or Write right. This is the close/replacement race after preflight.
  case operationFileResolution
  /// Reject `memoryOffset + length` UInt64 overflow before memory-object
  /// evidence. Object bounds proper remain memory evidence reached by copy.
  case validateMemoryIntervalArithmetic
  /// Resolve and pin the memory object with the inverse direction's right.
  case resolveMemoryObject
  /// Re-resolve the port and reserve bounded completion capacity. This is
  /// the ownership boundary between submission refusal and operation outcome.
  case reserveCompletion
  /// Write back changed file mappings before reading or overwriting backing
  /// bytes. Failure is completion evidence and no backing route is selected.
  case settleChangedMappings
  /// Select the exact native or server backing incarnation. A stale mount
  /// fails before transfer length, position or memory bytes are probed.
  case selectBackingRoute
  /// Native writes must represent their byte count as the machine signed
  /// count of the namespace transaction interface.
  case validateNativeWriteLength
  /// Prove a write's end position and file-size ceiling before memory bytes
  /// are copied, except for the empty native write and the server append
  /// whose single-write API can only prove position after gathering.
  case validateWritePosition
  /// Prove that a server atomic append's whole payload fits the mount's
  /// atomic transfer staging before copying even its first memory byte.
  case proveServerAppendAtomicCapacity
  /// Gather the whole server append payload from the memory object before
  /// the single wire write. A gather failure publishes no prefix.
  case gatherServerAppendPayload
  /// Perform the native transaction or server wire transfer, copying memory
  /// object bytes in the same bounded piece order as production.
  case transferMemoryData
  /// Finish the reserved completion exactly once after the backing's last
  /// use of operation state.
  case publishCompletion
  /// Release the object pin after completion publication. A waiter woken by
  /// the packet can therefore run before the pin is dropped, but object
  /// storage cannot be retired while the transfer still uses it.
  case releaseMemoryObjectPin
}

public struct FileMemoryPlan: Equatable, Sendable {
  public var outcome: FileMemorySubmissionOutcome
  public var steps: [FileMemoryStep]

  public init(outcome: FileMemorySubmissionOutcome, steps: [FileMemoryStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

func fileMemoryObjectError(
  _ evidence: FileMemoryObjectEvidence
) -> SyscallErrorCode? {
  switch evidence {
  case .missing: .invalidHandle
  case .wrongType: .wrongType
  case .lackingRights: .accessDenied
  case .present: nil
  }
}

/// Evaluate the mutable edge of `File.readMemory`, positional
/// `File.writeMemory` or atomic-append `File.writeMemory` after fixed operand
/// validation has accepted the call. The oracle deliberately uses evidence
/// summaries rather than addresses and object identifiers: the contract is
/// which proof wins, which memory can be probed, exactly which bytes are
/// reported, and who owns the completion and memory pin.
public func assessFileMemoryWire(
  operation: FileMemoryOperation,
  evidence: FileMemoryMutableEvidence
) -> FileMemoryPlan {
  var steps: [FileMemoryStep] = [.preflightFileResolution]
  var memoryPinHeld = false

  func refused(_ error: SyscallErrorCode) -> FileMemoryPlan {
    if memoryPinHeld { steps.append(.releaseMemoryObjectPin) }
    return FileMemoryPlan(outcome: .refused(error), steps: steps)
  }
  func completion(_ completion: FileMemoryCompletion) -> FileMemoryPlan {
    steps.append(.publishCompletion)
    if memoryPinHeld { steps.append(.releaseMemoryObjectPin) }
    return FileMemoryPlan(outcome: .submitted(completion), steps: steps)
  }
  func failed(_ error: SyscallErrorCode) -> FileMemoryPlan {
    completion(.failed(error.rawValue))
  }

  if let error = fileControlObjectError(evidence.preflightFile) { return refused(error) }
  steps.append(.preflightPortResolution)
  if let error = fileControlPreflightPortError(evidence.preflightPort) { return refused(error) }

  steps.append(.operationFileResolution)
  if let error = fileControlObjectError(evidence.operationFile) { return refused(error) }

  steps.append(.validateMemoryIntervalArithmetic)
  guard !evidence.memoryIntervalOverflows else { return refused(.outOfRange) }

  steps.append(.resolveMemoryObject)
  if let error = fileMemoryObjectError(evidence.memoryObject) { return refused(error) }
  memoryPinHeld = true

  steps.append(.reserveCompletion)
  if let error = fileControlPortError(evidence.reservationPort) { return refused(error) }
  guard evidence.reservationHasCapacity else { return refused(.quotaExceeded) }

  steps.append(.settleChangedMappings)
  guard evidence.settleFile == .settled else {
    // Namespace FileCode.ioFailed, wire error 70.
    return completion(.failed(70))
  }

  steps.append(.selectBackingRoute)
  guard evidence.route != .stale else { return failed(.invalidHandle) }

  if operation != .read, evidence.route == .nativeVolume {
    steps.append(.validateNativeWriteLength)
    guard !evidence.lengthBeyondIntMax else { return failed(.outOfRange) }

    // Native TRFS answers an empty write before measuring its position. A
    // nonempty positional or append end is proved before the producer can
    // copy even one byte out of the memory object.
    if evidence.requestedBytes != 0 {
      steps.append(.validateWritePosition)
      guard evidence.position == .inRange else { return failed(.outOfRange) }
    }
  }

  if operation == .write, evidence.route == .serverVolume {
    // The server positional form checks the whole range before its piece
    // loop, including the empty write.
    steps.append(.validateWritePosition)
    guard evidence.position == .inRange else { return failed(.outOfRange) }
  }

  if operation == .appendWrite, evidence.route == .serverVolume {
    steps.append(.proveServerAppendAtomicCapacity)
    guard evidence.append != .exceedsAtomicCapacity else { return failed(.outOfRange) }
    steps.append(.gatherServerAppendPayload)
    guard evidence.append != .gatherFailed else { return failed(.outOfRange) }
    // The server receives bytes rather than a producer, so the payload has
    // necessarily been gathered when its single write proves end position.
    steps.append(.validateWritePosition)
    guard evidence.position == .inRange else { return failed(.outOfRange) }
  }

  steps.append(.transferMemoryData)
  switch evidence.transfer {
  case .completed:
    return completion(.transferred(evidence.requestedBytes))
  case .short(let count):
    return completion(.transferred(count))
  case .failed(let failure):
    if operation == .write, evidence.route == .serverVolume, failure.bytesBeforeFailure != 0 {
      return completion(.transferred(failure.bytesBeforeFailure))
    }
    if failure.source == .memoryObject {
      return failed(.outOfRange)
    }
    return completion(.failed(failure.error))
  }
}

/// Which backing incarnation answers a `File.info` query. A stale incarnation
/// is InvalidHandle; a native or server backing failure is the production
/// boundary's Internal result rather than a filesystem-specific error.
public enum FileInfoBackingEvidence: Equatable, Sendable {
  case nativeVolume
  case serverVolume
  case stale
}

/// Terminal file-metadata evidence of the selected backing.
public enum FileInfoMetadataEvidence: Equatable, Sendable {
  case present
  case backingFailed
}

/// Native allocated-byte evidence. Production requires the mounted snapshot's
/// exact backing byte count for a native answer; its absence is Internal
/// rather than a rounded size substitute.
public enum FileInfoAllocationEvidence: Equatable, Sendable {
  case exact
  case unavailable
}

/// The synchronous copy-out edge of the fixed record.
public enum FileInfoCopyEvidence: Equatable, Sendable {
  case written
  case faulted
}

/// All mutable evidence one `File.info` call can consume. Defaults are the
/// successful native path.
public struct FileInfoMutableEvidence: Equatable, Sendable {
  public var preflightFile: FileControlObjectEvidence = .present
  public var operationFile: FileControlObjectEvidence = .present
  public var backing: FileInfoBackingEvidence = .nativeVolume
  public var metadata: FileInfoMetadataEvidence = .present
  public var nativeAllocation: FileInfoAllocationEvidence = .exact
  public var copyOut: FileInfoCopyEvidence = .written

  public init(
    preflightFile: FileControlObjectEvidence = .present,
    operationFile: FileControlObjectEvidence = .present,
    backing: FileInfoBackingEvidence = .nativeVolume,
    metadata: FileInfoMetadataEvidence = .present,
    nativeAllocation: FileInfoAllocationEvidence = .exact,
    copyOut: FileInfoCopyEvidence = .written
  ) {
    self.preflightFile = preflightFile
    self.operationFile = operationFile
    self.backing = backing
    self.metadata = metadata
    self.nativeAllocation = nativeAllocation
    self.copyOut = copyOut
  }
}

/// The externally visible result of synchronous `File.info`.
public enum FileInfoOutcome: Equatable, Sendable {
  case refused(SyscallErrorCode)
  case written
}

/// The ordered mutable-evidence edges of `File.info`.
public enum FileInfoStep: Equatable, Sendable {
  /// Provider preflight proves that the name is a File before fixed output
  /// memory or backing metadata is examined. The call requires no rights bit.
  case preflightFileResolution
  /// The object boundary resolves the file again, covering close or
  /// replacement between preflight and the synchronous query.
  case operationFileResolution
  /// Select the exact native or server backing incarnation. There is no
  /// fallback after a backing answers an error, only when no incarnation of
  /// the first kind exists.
  case selectBackingRoute
  /// Query the file metadata of the selected backing.
  case queryFileMetadata
  /// Native answers measure exact allocated bytes from the mounted snapshot;
  /// a rounded size is not a substitute for that evidence.
  case measureNativeAllocation
  /// Construct the complete fixed 48-byte record in kernel storage before
  /// the one fault-recoverable copy-out.
  case constructInfoRecord
  /// Copy the record to user memory. A fault is InvalidArgument for the whole
  /// call even if the hardware copy left an earlier byte prefix.
  case copyOutInfoRecord
}

public struct FileInfoPlan: Equatable, Sendable {
  public var outcome: FileInfoOutcome
  public var steps: [FileInfoStep]

  public init(outcome: FileInfoOutcome, steps: [FileInfoStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate the mutable edge of synchronous `File.info` after its fixed
/// 48-byte output-span validation has accepted the call. The operation has no
/// completion port: every result is the call's inline status.
public func assessFileInfoMutableWire(
  evidence: FileInfoMutableEvidence
) -> FileInfoPlan {
  var steps: [FileInfoStep] = [.preflightFileResolution]
  func refused(_ error: SyscallErrorCode) -> FileInfoPlan {
    FileInfoPlan(outcome: .refused(error), steps: steps)
  }

  if let error = fileControlObjectError(evidence.preflightFile) { return refused(error) }
  steps.append(.operationFileResolution)
  if let error = fileControlObjectError(evidence.operationFile) { return refused(error) }

  steps.append(.selectBackingRoute)
  guard evidence.backing != .stale else { return refused(.invalidHandle) }

  steps.append(.queryFileMetadata)
  guard evidence.metadata == .present else { return refused(.internal) }

  if evidence.backing == .nativeVolume {
    steps.append(.measureNativeAllocation)
    guard evidence.nativeAllocation == .exact else { return refused(.internal) }
  }

  steps.append(.constructInfoRecord)
  steps.append(.copyOutInfoRecord)
  guard evidence.copyOut == .written else { return refused(.invalidArgument) }
  return FileInfoPlan(outcome: .written, steps: steps)
}
