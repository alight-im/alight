/// Canonical version-one object-information wire encoding for processes and
/// jobs (LibTessera §11.2). The object-information owner serializes these
/// values after the semantic owner has produced one consistent snapshot. This
/// codec owns only byte order, field placement and reserved-zero validation;
/// it does not sample process, thread, memory, handle or job state itself, so
/// serialization cannot disagree with the accounting owner merely because it
/// was invoked at a different time.
///
/// Both encoders validate the complete caller-pinned output before writing a
/// byte. An undersized output is left unchanged: object information is read
/// by observational tooling as well as lifecycle authority consumers, and a
/// prefix of a 96- or 48-byte record must never be mistaken for a complete
/// version-one answer. Both decoders validate reserved bytes because a future
/// version is the only owner that may give them meaning.
public enum ProcessInformationWire {
  /// Exact size of the version-one LibTessera `ProcessInfo` record.
  public static let byteCount = 96

  /// Write `information` as one canonical little-endian version-one record.
  /// Refusal happens before byte one is written when the output cannot hold
  /// the complete record or when the state/reason pair is outside the
  /// semantic contract: a terminated process must carry its first claimant's
  /// reason. Nonterminated states deliberately do not make the reason or exit
  /// code invalid: termination claims are exact before the completed effect
  /// sequence reaches terminated state, and wire readers use state to decide
  /// whether those fields are meaningful.
  @discardableResult
  public static func write(
    _ information: ProcessInformation,
    into output: UnsafeMutableRawBufferPointer
  ) -> ProcessInformationWireWriteOutcome {
    guard output.count >= byteCount else { return .outputTooSmall }
    guard information.state != .terminated || information.terminationReason != nil else {
      return .terminatedWithoutReason
    }
    storeUInt64(information.processId, into: output, at: 0)
    storeUInt64(information.jobId, into: output, at: 8)
    storeUInt64(information.appId, into: output, at: 16)
    storeUInt32(UInt32(information.state.rawValue), into: output, at: 24)
    output[28] = information.isMain ? 1 : 0
    output[29] = 0
    output[30] = 0
    output[31] = 0
    storeUInt64(UInt64(bitPattern: information.exitCode), into: output, at: 32)
    storeUInt64(information.startTime, into: output, at: 40)
    storeUInt64(information.cpuTime, into: output, at: 48)
    storeUInt32(information.threadCount, into: output, at: 56)
    storeUInt32(information.handleCount, into: output, at: 60)
    storeUInt64(information.residentBytes, into: output, at: 64)
    storeUInt64(information.mappedBytes, into: output, at: 72)
    let terminationReason = information.terminationReason.map { UInt32($0.rawValue) } ?? 0
    storeUInt32(terminationReason, into: output, at: 80)
    storeUInt32(0, into: output, at: 84)
    storeUInt64(0, into: output, at: 88)
    return .written
  }

  /// Parse one complete version-one record. A short or malformed input is
  /// refused without inventing a partially populated semantic snapshot.
  public static func parse(
    _ bytes: UnsafeRawBufferPointer
  ) -> ProcessInformationWireAssessment {
    guard bytes.count >= byteCount else { return .refused(.shortInput) }
    guard bytes[29] == 0, bytes[30] == 0, bytes[31] == 0,
      loadUInt32(bytes, at: 84) == 0, loadUInt64(bytes, at: 88) == 0
    else { return .refused(.nonzeroReserved) }
    guard bytes[28] == 0 || bytes[28] == 1 else {
      return .refused(.invalidIsMain(bytes[28]))
    }
    let stateValue = loadUInt32(bytes, at: 24)
    guard let state = ProcessExecutionVisibleState(rawValue: UInt8(stateValue)),
      UInt32(state.rawValue) == stateValue
    else { return .refused(.unknownState(stateValue)) }
    let reasonValue = loadUInt32(bytes, at: 80)
    let terminationReason: ProcessInformationTerminationReason?
    if reasonValue == 0 {
      // Wire zero is both `.exited` and the version-one absence encoding.
      // The contract resolves that ambiguity through `state`: live readers
      // ignore the field, while terminated readers interpret it as exited.
      terminationReason = state == .terminated ? .exited : nil
    } else if let reason = ProcessInformationTerminationReason(rawValue: UInt8(reasonValue)),
      UInt32(reason.rawValue) == reasonValue
    {
      terminationReason = reason
    } else {
      return .refused(.unknownTerminationReason(reasonValue))
    }
    return .valid(
      ProcessInformation(
        processId: loadUInt64(bytes, at: 0),
        jobId: loadUInt64(bytes, at: 8),
        appId: loadUInt64(bytes, at: 16),
        state: state,
        isMain: bytes[28] != 0,
        exitCode: Int64(bitPattern: loadUInt64(bytes, at: 32)),
        startTime: loadUInt64(bytes, at: 40),
        cpuTime: loadUInt64(bytes, at: 48),
        threadCount: loadUInt32(bytes, at: 56),
        handleCount: loadUInt32(bytes, at: 60),
        residentBytes: loadUInt64(bytes, at: 64),
        mappedBytes: loadUInt64(bytes, at: 72),
        terminationReason: terminationReason))
  }

  private static func loadUInt32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
    UInt32(bytes[offset])
      | UInt32(bytes[offset + 1]) << 8
      | UInt32(bytes[offset + 2]) << 16
      | UInt32(bytes[offset + 3]) << 24
  }

  private static func loadUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
    UInt64(loadUInt32(bytes, at: offset))
      | UInt64(loadUInt32(bytes, at: offset + 4)) << 32
  }

  private static func storeUInt32(
    _ value: UInt32, into output: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    output[offset] = UInt8(truncatingIfNeeded: value)
    output[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    output[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
    output[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
  }

  private static func storeUInt64(
    _ value: UInt64, into output: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    storeUInt32(UInt32(truncatingIfNeeded: value), into: output, at: offset)
    storeUInt32(UInt32(truncatingIfNeeded: value >> 32), into: output, at: offset + 4)
  }
}

public enum ProcessInformationWireWriteOutcome: Equatable, Sendable {
  case written
  case outputTooSmall
  case terminatedWithoutReason
}

public enum ProcessInformationWireIssue: Equatable, Sendable {
  case shortInput
  case invalidIsMain(UInt8)
  case unknownState(UInt32)
  case unknownTerminationReason(UInt32)
  case nonzeroReserved
}

public enum ProcessInformationWireAssessment: Equatable, Sendable {
  case valid(ProcessInformation)
  case refused(ProcessInformationWireIssue)
}

extension ProcessExecutionLifecycle {
  /// Write the process information snapshot owned by this lifecycle as one
  /// canonical version-one record. The execution owner is the only sampling
  /// point; object and memory owner counts have already been published into
  /// that snapshot by their exact level-state edges. Refusal mutates no
  /// output byte at the wire layer.
  public func writeInformation(
    into output: UnsafeMutableRawBufferPointer
  ) -> ProcessInformationWireWriteOutcome {
    ProcessInformationWire.write(information, into: output)
  }
}

/// Canonical version-one object-information wire encoding for jobs. As with
/// process information, membership counts and subtree resources are semantic
/// inputs maintained by the job owner; this codec only fixes their public
/// little-endian representation.
public enum JobInformationWire {
  /// Exact size of the version-one LibTessera `JobInfo` record.
  public static let byteCount = 48

  /// Write `information` as one canonical little-endian version-one record.
  /// Returns false without changing `output` when it cannot hold the complete
  /// record.
  @discardableResult
  public static func write(
    _ information: JobInformation,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard output.count >= byteCount else { return false }
    storeUInt64(information.jobId, into: output, at: 0)
    storeUInt64(information.parentJobId, into: output, at: 8)
    storeUInt32(information.processCount, into: output, at: 16)
    storeUInt32(information.childJobCount, into: output, at: 20)
    storeUInt32(information.state.rawValue, into: output, at: 24)
    storeUInt32(0, into: output, at: 28)
    storeUInt64(information.residentBytes, into: output, at: 32)
    storeUInt64(information.cpuTime, into: output, at: 40)
    return true
  }

  /// Parse one complete version-one record. Unknown state or nonzero reserved
  /// space is malformed input, never a partially populated snapshot.
  public static func parse(
    _ bytes: UnsafeRawBufferPointer
  ) -> JobInformationWireAssessment {
    guard bytes.count >= byteCount else { return .refused(.shortInput) }
    guard loadUInt32(bytes, at: 28) == 0 else { return .refused(.nonzeroReserved) }
    let stateValue = loadUInt32(bytes, at: 24)
    guard let state = JobInformationState(rawValue: stateValue) else {
      return .refused(.unknownState(stateValue))
    }
    return .valid(
      JobInformation(
        jobId: loadUInt64(bytes, at: 0),
        parentJobId: loadUInt64(bytes, at: 8),
        processCount: loadUInt32(bytes, at: 16),
        childJobCount: loadUInt32(bytes, at: 20),
        state: state,
        residentBytes: loadUInt64(bytes, at: 32),
        cpuTime: loadUInt64(bytes, at: 40)))
  }

  private static func loadUInt32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
    UInt32(bytes[offset])
      | UInt32(bytes[offset + 1]) << 8
      | UInt32(bytes[offset + 2]) << 16
      | UInt32(bytes[offset + 3]) << 24
  }

  private static func loadUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
    UInt64(loadUInt32(bytes, at: offset))
      | UInt64(loadUInt32(bytes, at: offset + 4)) << 32
  }

  private static func storeUInt32(
    _ value: UInt32, into output: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    output[offset] = UInt8(truncatingIfNeeded: value)
    output[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    output[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
    output[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
  }

  private static func storeUInt64(
    _ value: UInt64, into output: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    storeUInt32(UInt32(truncatingIfNeeded: value), into: output, at: offset)
    storeUInt32(UInt32(truncatingIfNeeded: value >> 32), into: output, at: offset + 4)
  }
}

public enum JobInformationWireIssue: Equatable, Sendable {
  case shortInput
  case unknownState(UInt32)
  case nonzeroReserved
}

public enum JobInformationWireAssessment: Equatable, Sendable {
  case valid(JobInformation)
  case refused(JobInformationWireIssue)
}

public enum JobInformationPublicationOutcome: Equatable, Sendable {
  case written
  case unknownJob
  case outputTooSmall
}

extension JobTable {
  /// Write the exact recursive job-information snapshot for one live job.
  /// Lookup, state derivation, recursive accounting projection and output
  /// capacity refusal share this edge so callers cannot substitute a stale
  /// independently sampled record for the table's current generation. The
  /// wire writer still refuses before byte one when the output is short.
  public func writeInformation(
    of job: UInt64,
    into output: UnsafeMutableRawBufferPointer
  ) -> JobInformationPublicationOutcome {
    guard let information = jobInformation(of: job) else { return .unknownJob }
    return JobInformationWire.write(information, into: output) ? .written : .outputTooSmall
  }
}
