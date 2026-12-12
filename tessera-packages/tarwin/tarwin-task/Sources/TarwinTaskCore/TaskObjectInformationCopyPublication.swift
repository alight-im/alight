/// Result of publishing one task-owned version-one Object.info record into
/// user memory. The distinction between caller sizing, object evidence,
/// machine scratch and copy faults is exact because each has a different
/// public or remediation owner. In particular `.copyFault` is not a partial
/// byte count: the copy owner is asked for the complete canonical record and
/// reports whether that complete copy succeeded.
public enum TaskObjectInformationCopyOutcome: Equatable, Sendable {
  /// The complete record reached the user output. `byteCount` is always the
  /// topic's complete version-one record size, never the caller's larger
  /// capacity and never a truncated transport count.
  case written(byteCount: UInt64)
  /// The caller's already validated capacity cannot hold the complete
  /// version-one record. No semantic object lookup, scratch write or user
  /// copy was attempted.
  case outputTooSmall(required: UInt64)
  /// The exact object evidence does not denote live state owned by the
  /// semantic producer. Object-authority mapping remains with the object
  /// owner; this outcome keeps missing task state distinct from malformed
  /// scalar input and sizing.
  case unknownObject
  /// The fault-recoverable user-copy owner refused the complete canonical
  /// record. As in other user-memory copies, refusal is not a rollback
  /// guarantee for bytes the copy owner may already have written.
  case copyFault(byteCount: UInt64)
  /// The kernel scratch supplied by the composition cannot hold the complete
  /// canonical record. This is machine-composition evidence, never user
  /// input, and is detected before object state is sampled.
  case scratchTooSmall(required: UInt64, actual: UInt64)
  /// The semantic entry point was composed for a different task topic. This
  /// is machine-composition evidence rather than a foreign-topic answer.
  case topicMismatch(expected: TaskObjectInformationTopic, actual: TaskObjectInformationTopic)
  /// The process execution owner's snapshot cannot be represented by the
  /// closed version-one process wire schema.
  case invalidProcessSnapshot
  /// The thread execution owner's snapshot carries a QoS outside the closed
  /// zero-through-five version-one domain.
  case invalidThreadQoS(UInt32)
  /// A wire writer refused despite machine evidence that had already proved
  /// sufficient scratch and a valid semantic snapshot. This is composition
  /// corruption, not user evidence.
  case inconsistentWireRefusal
}

/// Canonical owner-composed publication of task-owned Object.info bytes into
/// user memory.
///
/// TA-127 makes semantic lookup plus wire serialization exact, while TA-128
/// makes scalar width, output geometry, topic ownership and required sizing
/// exact. This edge joins those two facts without giving user memory to the
/// wire codec: serialization first completes in caller-supplied fixed kernel
/// scratch, then the exact complete prefix is handed to the machine's
/// fault-recoverable user-copy owner. A short user answer is therefore a pure
/// sizing answer with no object lookup and no bytes written, while a wire
/// refusal can never be mistaken for a copy fault or partial publication.
///
/// The copy closure receives `(outputAddress, exactRecordBytes)`. It must use
/// unprivileged or otherwise fault-recoverable user access and must copy the
/// complete borrowed prefix before returning true. The object owner's handle
/// lookup, Inspect rights, object lifetime and foreign-topic routing remain
/// outside this task-owned post-authority edge.
public enum TaskObjectInformationCopyPublication {
  private static func prepare(
    _ request: TaskObjectInformationRequest,
    expectedTopic: TaskObjectInformationTopic,
    scratch: UnsafeMutableRawBufferPointer
  ) -> TaskObjectInformationCopyOutcome? {
    guard request.topic == expectedTopic else {
      return .topicMismatch(expected: expectedTopic, actual: request.topic)
    }
    switch request.outputSizing {
    case .sufficient:
      break
    case .tooSmall(let required):
      return .outputTooSmall(required: required)
    }
    let required = request.requiredByteCount
    guard UInt64(scratch.count) >= required else {
      return .scratchTooSmall(required: required, actual: UInt64(scratch.count))
    }
    return nil
  }

  private static func copy(
    _ request: TaskObjectInformationRequest,
    scratch: UnsafeMutableRawBufferPointer,
    copyToUser: (UInt64, UnsafeRawBufferPointer) -> Bool
  ) -> TaskObjectInformationCopyOutcome {
    let count = Int(request.requiredByteCount)
    let bytes = UnsafeRawBufferPointer(rebasing: scratch[0..<count])
    return copyToUser(request.scalar.outputAddress, bytes)
      ? .written(byteCount: request.requiredByteCount)
      : .copyFault(byteCount: request.requiredByteCount)
  }

  /// Publish the exact process-information snapshot owned by `lifecycle`.
  /// The process identity, state, counts and owner-published memory/handle
  /// terms are sampled only after the output is known to be large enough and
  /// the fixed scratch is known to be complete.
  public static func publishProcess(
    _ lifecycle: borrowing ProcessExecutionLifecycle,
    request: TaskObjectInformationRequest,
    scratch: UnsafeMutableRawBufferPointer,
    copyToUser: (UInt64, UnsafeRawBufferPointer) -> Bool
  ) -> TaskObjectInformationCopyOutcome {
    if let refusal = prepare(request, expectedTopic: .process, scratch: scratch) {
      return refusal
    }
    switch lifecycle.writeInformation(into: scratch) {
    case .written:
      return copy(request, scratch: scratch, copyToUser: copyToUser)
    case .terminatedWithoutReason:
      return .invalidProcessSnapshot
    case .outputTooSmall:
      return .inconsistentWireRefusal
    }
  }

  /// Publish the exact generationed thread-information snapshot owned by
  /// `lifecycle`. `token` is the object owner's post-authority evidence for
  /// the thread generation whose record is requested; unknown generationed
  /// evidence is distinct from a copy fault or short output.
  public static func publishThread(
    _ lifecycle: borrowing ProcessExecutionLifecycle,
    token: ThreadExecutionToken,
    request: TaskObjectInformationRequest,
    scratch: UnsafeMutableRawBufferPointer,
    copyToUser: (UInt64, UnsafeRawBufferPointer) -> Bool
  ) -> TaskObjectInformationCopyOutcome {
    if let refusal = prepare(request, expectedTopic: .thread, scratch: scratch) {
      return refusal
    }
    switch lifecycle.writeThreadInformation(of: token, into: scratch) {
    case .written:
      return copy(request, scratch: scratch, copyToUser: copyToUser)
    case .unknownThread:
      return .unknownObject
    case .invalidQoS(let qos):
      return .invalidThreadQoS(qos)
    case .outputTooSmall:
      return .inconsistentWireRefusal
    }
  }

  /// Publish the exact recursive job-information snapshot owned by `jobs`.
  /// Job lookup remains generationed table evidence, while recursive state
  /// derivation and fixed-size serialization stay inside the TA-127 edge.
  public static func publishJob(
    _ jobs: borrowing JobTable,
    job: UInt64,
    request: TaskObjectInformationRequest,
    scratch: UnsafeMutableRawBufferPointer,
    copyToUser: (UInt64, UnsafeRawBufferPointer) -> Bool
  ) -> TaskObjectInformationCopyOutcome {
    if let refusal = prepare(request, expectedTopic: .job, scratch: scratch) {
      return refusal
    }
    switch jobs.writeInformation(of: job, into: scratch) {
    case .written:
      return copy(request, scratch: scratch, copyToUser: copyToUser)
    case .unknownJob:
      return .unknownObject
    case .outputTooSmall:
      return .inconsistentWireRefusal
    }
  }
}
