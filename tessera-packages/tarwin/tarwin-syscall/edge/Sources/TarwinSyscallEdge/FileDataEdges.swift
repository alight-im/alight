import TarwinSyscallExact

/// Exact mutable-evidence edges of the scatter/gather File data plane after
/// the fixed operand validation of `FileStreamEdges`: positional `File.read`,
/// positional `File.write` and the atomic-append form of `File.write` whose
/// offset is `UInt64.max`. These plans bind the ordering a direct trap issuer
/// can observe: capability proofs before completion reservation, writeback
/// coherence before any backing transfer, no scatter-entry probing when the
/// backing incarnation is stale, a write's bounded list copied before its
/// payload is read, server append capacity proved before payload gathering,
/// and exactly one completion carrying either a byte count or the first
/// terminal error. Filesystem layout, server wire batching and cache policy
/// remain implementation evidence.

/// The scatter operation whose mutable edge is assessed. Append is a write
/// wire fact (offset `UInt64.max`), not mutable evidence.
public enum FileDataOperation: Equatable, Sendable {
  case read
  case write
  case appendWrite
}

/// The first terminal evidence of a write's copied scatter list. Production
/// copies the bounded list once into pinned mount storage, then validates the
/// copied entries in order. When several entries are malformed, this value is
/// the first one the ordered scan reaches; entries after it are not evidence
/// of the call.
public enum FileWriteScatterEvidence: Equatable, Sendable {
  case usable
  /// The mount's pinned scatter staging cannot hold even the already bounded
  /// list. This is malformed input evidence rather than capacity backpressure.
  case scratchTooSmall
  /// Copying the bounded list itself faulted.
  case copyFailed
  /// A copied entry names memory outside the caller's user range.
  case entryOutsideUserRange
  /// Adding one copied entry's length overflowed the total byte count.
  case totalOverflow
  /// The total does not fit the machine signed byte count used by the native
  /// volume transaction interface. The server transfer carries UInt64 lengths
  /// and has no such edge of its own.
  case totalBeyondIntMax
}

/// The first terminal malformed-entry evidence of a read. Read entries are
/// copied one at a time as the transfer reaches them; a malformed entry that
/// is never reached because an earlier transfer ended the call is not this
/// evidence. Any malformed entry that is reached is terminal for the whole
/// read even after earlier bytes reached user memory.
public enum FileReadScatterEvidence: Equatable, Sendable {
  case usable
  case entryCopyFailed
  case entryOutsideUserRange
}

/// Write end-range evidence after the copied list's total is known. For a
/// positional write this is the caller's offset plus total; for an append it
/// is the backing end-of-file position plus total. The native transaction
/// proves the range before payload bytes are read, while a server append has
/// necessarily gathered its bytes before its single-write API can prove it.
public enum FileDataPositionEvidence: Equatable, Sendable {
  case inRange
  case outOfRange
}

/// Server-volume atomic-append evidence. A server append is one wire write:
/// its whole payload must fit the mount's atomic transfer staging before any
/// payload byte is read, and then is gathered completely before the server is
/// asked to publish it. Native TRFS instead presents one write transaction to
/// the namespace and has no separate gather edge.
public enum FileAppendEvidence: Equatable, Sendable {
  case withinAtomicCapacity
  case exceedsAtomicCapacity
  case gatherFailed
}

/// Whether a transfer failure came from accessing user memory or from the
/// backing filesystem/server. Scatter user-memory failure is always
/// InvalidArgument regardless of what the backing would have answered; a
/// backing failure carries its exact low wire error.
public enum FileDataTransferFailureSource: Equatable, Sendable {
  case userMemory
  case backing
}

/// One transfer failure. `bytesBeforeFailure` counts bytes whose backing or
/// wire operations had already succeeded in a server positional write. Reads
/// never convert those bytes into success: their error is terminal for the
/// whole call. Native positional writes commit through one namespace write
/// result, so a failure result has no partial byte count to publish.
public struct FileDataTransferFailure: Equatable, Sendable {
  public var error: UInt32
  public var bytesBeforeFailure: UInt64
  public var source: FileDataTransferFailureSource

  public init(
    error: UInt32, bytesBeforeFailure: UInt64 = 0,
    source: FileDataTransferFailureSource = .backing
  ) {
    self.error = error
    self.bytesBeforeFailure = bytesBeforeFailure
    self.source = source
  }
}

/// Terminal transfer evidence after every malformed-shape edge has passed.
/// `short` is a successful backing short transfer, not an error: the byte
/// count is the operation's answer.
public enum FileDataTransferEvidence: Equatable, Sendable {
  case completed
  case short(UInt64)
  case failed(FileDataTransferFailure)
}

/// All mutable evidence one scatter data-plane call can consume. Defaults are
/// the successful one-byte path so tests can change exactly the evidence
/// under examination.
public struct FileDataMutableEvidence: Equatable, Sendable {
  public var preflightFile: FileControlObjectEvidence = .present
  public var preflightPort: FileControlPortEvidence = .present
  public var operationFile: FileControlObjectEvidence = .present
  public var reservationPort: FileControlPortEvidence = .present
  public var reservationHasCapacity = true
  public var settleFile: FileControlCoherenceEvidence = .settled
  public var route: FileControlRouteEvidence = .nativeVolume
  public var requestedBytes: UInt64 = 1
  public var writeScatter: FileWriteScatterEvidence = .usable
  public var readScatter: FileReadScatterEvidence = .usable
  public var position: FileDataPositionEvidence = .inRange
  public var append: FileAppendEvidence = .withinAtomicCapacity
  public var transfer: FileDataTransferEvidence = .completed

  public init(
    preflightFile: FileControlObjectEvidence = .present,
    preflightPort: FileControlPortEvidence = .present,
    operationFile: FileControlObjectEvidence = .present,
    reservationPort: FileControlPortEvidence = .present,
    reservationHasCapacity: Bool = true,
    settleFile: FileControlCoherenceEvidence = .settled,
    route: FileControlRouteEvidence = .nativeVolume,
    requestedBytes: UInt64 = 1,
    writeScatter: FileWriteScatterEvidence = .usable,
    readScatter: FileReadScatterEvidence = .usable,
    position: FileDataPositionEvidence = .inRange,
    append: FileAppendEvidence = .withinAtomicCapacity,
    transfer: FileDataTransferEvidence = .completed
  ) {
    self.preflightFile = preflightFile
    self.preflightPort = preflightPort
    self.operationFile = operationFile
    self.reservationPort = reservationPort
    self.reservationHasCapacity = reservationHasCapacity
    self.settleFile = settleFile
    self.route = route
    self.requestedBytes = requestedBytes
    self.writeScatter = writeScatter
    self.readScatter = readScatter
    self.position = position
    self.append = append
    self.transfer = transfer
  }
}

/// The completion payload of a submitted scatter operation. The count is the
/// exact result0 byte count; the error is the exact low wire error code before
/// its subsystem is packed beside it.
public enum FileDataCompletion: Equatable, Sendable {
  case transferred(UInt64)
  case failed(UInt32)
}

/// The externally visible submission result of a scatter data-plane call.
public enum FileDataSubmissionOutcome: Equatable, Sendable {
  /// The call refused before completion reservation. No operation exists and
  /// no completion will arrive.
  case refused(SyscallErrorCode)
  /// The call owns exactly one completion, already finished inside the call.
  case submitted(FileDataCompletion)
}

/// The ordered mutable-evidence edges of one scatter data-plane call.
public enum FileDataStep: Equatable, Sendable {
  /// Provider preflight: prove the File capability before the completion
  /// port and before fixed scatter-span validation can matter.
  case preflightFileResolution
  /// Provider preflight: prove the completion port. Zero passes here as the
  /// absent-port form and is refused only by reservation.
  case preflightPortResolution
  /// The object boundary resolves the file again with the operation's exact
  /// Read or Write right. This is the close/replacement race after preflight.
  case operationFileResolution
  /// Re-resolve the port and reserve bounded completion capacity. This is
  /// the ownership boundary between submission refusal and operation outcome.
  case reserveCompletion
  /// Write back changed file mappings before reading or overwriting backing
  /// bytes. Failure is completion evidence and no backing route is selected.
  case settleChangedMappings
  /// Select the exact native or server backing incarnation. A stale mount
  /// fails before any scatter entry or payload memory is probed.
  case selectBackingRoute
  /// Copy a write's bounded scatter list once into pinned mount storage.
  case copyWriteScatterList
  /// Validate copied write entries and their total before payload bytes are
  /// read. Later user writes to the list cannot change the call's shape.
  case validateWriteScatterEntries
  /// Validate a positional write's offset plus total against the backing
  /// file-size ceiling before reading payload memory.
  case validateWritePosition
  /// Prove that a server atomic append's whole payload fits the mount's
  /// atomic transfer staging before reading even its first payload byte.
  case proveServerAppendAtomicCapacity
  /// Gather the whole server append payload before the single wire write.
  case gatherServerAppendPayload
  /// Perform the native transaction or server wire transfer. Read entries
  /// are copied and validated incrementally inside this edge as the transfer
  /// reaches them; write payload bytes come from the already copied list.
  case transferScatterData
  /// Finish the reserved completion exactly once after the backing's last
  /// use of operation state.
  case publishCompletion
}

public struct FileDataPlan: Equatable, Sendable {
  public var outcome: FileDataSubmissionOutcome
  public var steps: [FileDataStep]

  public init(outcome: FileDataSubmissionOutcome, steps: [FileDataStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate the mutable edge of `File.read`, positional `File.write` or
/// atomic-append `File.write` after fixed count, entry-width and list-span
/// validation has accepted the call. The oracle deliberately does not make
/// handle numbers, user addresses or lengths input facts beyond the evidence
/// summaries: the mutable contract is which proof wins, which memory can be
/// probed, and who owns the completion.
public func assessFileDataWire(
  operation: FileDataOperation,
  evidence: FileDataMutableEvidence
) -> FileDataPlan {
  var steps: [FileDataStep] = [.preflightFileResolution]
  func refused(_ error: SyscallErrorCode) -> FileDataPlan {
    FileDataPlan(outcome: .refused(error), steps: steps)
  }
  func submitted(_ completion: FileDataCompletion) -> FileDataPlan {
    FileDataPlan(outcome: .submitted(completion), steps: steps)
  }
  func completion(_ completion: FileDataCompletion) -> FileDataPlan {
    steps.append(.publishCompletion)
    return submitted(completion)
  }
  func failed(_ error: SyscallErrorCode) -> FileDataPlan {
    completion(.failed(error.rawValue))
  }

  if let error = fileControlObjectError(evidence.preflightFile) { return refused(error) }
  steps.append(.preflightPortResolution)
  if let error = fileControlPreflightPortError(evidence.preflightPort) { return refused(error) }

  steps.append(.operationFileResolution)
  if let error = fileControlObjectError(evidence.operationFile) { return refused(error) }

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

  if operation != .read {
    steps.append(.copyWriteScatterList)
    switch evidence.writeScatter {
    case .usable, .entryOutsideUserRange, .totalOverflow, .totalBeyondIntMax:
      break
    case .scratchTooSmall, .copyFailed:
      return failed(.invalidArgument)
    }

    steps.append(.validateWriteScatterEntries)
    switch evidence.writeScatter {
    case .usable:
      break
    case .scratchTooSmall, .copyFailed:
      // Those terminal edges returned above; these cases exist only because
      // Swift requires the enumeration to be exhaustive here.
      break
    case .entryOutsideUserRange:
      return failed(.invalidArgument)
    case .totalOverflow:
      return failed(.outOfRange)
    case .totalBeyondIntMax:
      if evidence.route == .nativeVolume { return failed(.outOfRange) }
    }

    if operation == .write {
      // Native TRFS answers a zero-length write before measuring its position;
      // the server form's whole-range precheck is still visible even at zero.
      if evidence.requestedBytes != 0 || evidence.route == .serverVolume {
        steps.append(.validateWritePosition)
        guard evidence.position == .inRange else { return failed(.outOfRange) }
      }
    }

    if operation == .appendWrite, evidence.route == .nativeVolume {
      // A native append is one transaction whose end position and size ceiling
      // are proved before the payload producer runs, except that an empty
      // write is already success.
      if evidence.requestedBytes != 0 {
        steps.append(.validateWritePosition)
        guard evidence.position == .inRange else { return failed(.outOfRange) }
      }
    }

    if operation == .appendWrite, evidence.route == .serverVolume {
      steps.append(.proveServerAppendAtomicCapacity)
      guard evidence.append != .exceedsAtomicCapacity else { return failed(.outOfRange) }
      steps.append(.gatherServerAppendPayload)
      guard evidence.append != .gatherFailed else { return failed(.invalidArgument) }
      // The server API receives bytes rather than a producer, so gathering has
      // already happened when it proves the end position and size ceiling.
      steps.append(.validateWritePosition)
      guard evidence.position == .inRange else { return failed(.outOfRange) }
    }
  }

  steps.append(.transferScatterData)
  if operation == .read, evidence.readScatter != .usable {
    return failed(.invalidArgument)
  }

  switch evidence.transfer {
  case .completed:
    return completion(.transferred(evidence.requestedBytes))
  case .short(let count):
    return completion(.transferred(count))
  case .failed(let failure):
    if operation == .write, evidence.route == .serverVolume, failure.bytesBeforeFailure != 0 {
      return completion(.transferred(failure.bytesBeforeFailure))
    }
    let error =
      failure.source == .userMemory ? SyscallErrorCode.invalidArgument.rawValue : failure.error
    return completion(.failed(error))
  }
}
