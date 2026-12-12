import TarwinObject
import TarwinObjectCalls
import TarwinTaskCore

/// Fixed-scratch machine publication edge for lifecycle-owned task object
/// information.
///
/// `TaskObjectInformationCopyPublication` deliberately leaves scratch storage
/// and the user-copy primitive with the machine composition. This adapter is
/// that composition for lifecycle's three version-one topics: it supplies the
/// single fixed 96-byte scratch extent, consumes the already classified
/// canonical request without reinterpreting scalar topic or version evidence,
/// and projects the detailed publication outcome onto the object-machine
/// outcome without inventing a second wire layout or a second copy owner.
///
/// These entry points are for an object that has already been proved by the
/// object owner to have the corresponding task kind. A caller composing them
/// for the wrong topic receives `.unsupported`; that result is machine
/// composition evidence, not object-authority evidence.
public enum LifecycleObjectInformationPublication {
  /// Largest complete version-one task information record. The fixed scratch
  /// is exactly this size on every architecture, so publication cannot become
  /// dependent on a platform allocator or object size.
  public static let maximumByteCount: UInt64 = 96

  /// Publish the process record of one already resolved execution owner.
  /// Capacity is answered before lifecycle state is sampled by the canonical
  /// core publication edge; no user byte is copied when the complete record
  /// cannot fit.
  public static func publishProcess(
    _ lifecycle: borrowing ProcessExecutionLifecycle,
    request: TaskObjectInformationRequest,
    copyToUser: (UInt64, UnsafeRawBufferPointer) -> Bool
  ) -> ObjectInfoOutcome {
    guard request.topic == .process else { return .unsupported }
    var scratchStorage = InlineArray<96, UInt8>(repeating: 0)
    return withUnsafeMutableBytes(of: &scratchStorage) { scratch in
      machineOutcome(unsafe TaskObjectInformationCopyPublication.publishProcess(
        lifecycle,
        request: request,
        scratch: scratch,
        copyToUser: copyToUser))
    }
  }

  /// Publish one thread record of the process execution owner. The token is
  /// exact owner evidence; this adapter neither mints it nor translates a
  /// caller-visible handle into one.
  public static func publishThread(
    _ lifecycle: borrowing ProcessExecutionLifecycle,
    token: ThreadExecutionToken,
    request: TaskObjectInformationRequest,
    copyToUser: (UInt64, UnsafeRawBufferPointer) -> Bool
  ) -> ObjectInfoOutcome {
    guard request.topic == .thread else { return .unsupported }
    var scratchStorage = InlineArray<96, UInt8>(repeating: 0)
    return withUnsafeMutableBytes(of: &scratchStorage) { scratch in
      machineOutcome(unsafe TaskObjectInformationCopyPublication.publishThread(
        lifecycle,
        token: token,
        request: request,
        scratch: scratch,
        copyToUser: copyToUser))
    }
  }

  /// Publish one job record from the already resolved job-table evidence.
  /// `job` is the job identity supplied to the job-table lookup operation,
  /// not the original object handle; handle interpretation remains above this
  /// machine publication edge.
  public static func publishJob(
    _ jobs: borrowing JobTable,
    job: UInt64,
    request: TaskObjectInformationRequest,
    copyToUser: (UInt64, UnsafeRawBufferPointer) -> Bool
  ) -> ObjectInfoOutcome {
    guard request.topic == .job else { return .unsupported }
    var scratchStorage = InlineArray<96, UInt8>(repeating: 0)
    return withUnsafeMutableBytes(of: &scratchStorage) { scratch in
      machineOutcome(unsafe TaskObjectInformationCopyPublication.publishJob(
        jobs,
        job: job,
        request: request,
        scratch: scratch,
        copyToUser: copyToUser))
    }
  }

  /// Publish one process record for the exact object pinned by the object
  /// owner. The header's kind and never-reused koid must both name the
  /// execution lifecycle supplied by the machine. A mismatch is composition
  /// corruption or missing semantic state, never a malformed caller scalar or
  /// a handle-authority failure, because handle validity and object kind were
  /// already decided before this machine edge.
  public static func publishProcessObject(
    _ lifecycle: borrowing ProcessExecutionLifecycle,
    object: UnsafePointer<ObjectHeader>,
    request: TaskObjectInformationRequest,
    copyToUser: (UInt64, UnsafeRawBufferPointer) -> Bool
  ) -> ObjectInfoOutcome {
    guard unsafe object.pointee.kind == TarwinKind.process,
      unsafe object.pointee.koid == lifecycle.processObjectKoid
    else { return .unsupported }
    return publishProcess(lifecycle, request: request, copyToUser: copyToUser)
  }

  /// Publish one thread record for the exact object pinned by the object
  /// owner. The object's stable koid is resolved to the resident generation
  /// inside the supplied process lifecycle rather than trusting a generation
  /// scalar carried across the call boundary. A thread whose execution
  /// generation has already retired has no lifecycle information answer even
  /// while object-handle lifetime remains owned elsewhere.
  public static func publishThreadObject(
    _ lifecycle: borrowing ProcessExecutionLifecycle,
    object: UnsafePointer<ObjectHeader>,
    request: TaskObjectInformationRequest,
    copyToUser: (UInt64, UnsafeRawBufferPointer) -> Bool
  ) -> ObjectInfoOutcome {
    let objectKoid = unsafe object.pointee.koid
    guard unsafe object.pointee.kind == TarwinKind.thread,
      let token = lifecycle.threadToken(forObjectID: objectKoid)
    else { return .unsupported }
    return publishThread(lifecycle, token: token, request: request, copyToUser: copyToUser)
  }

  /// Publish one job record for the exact object pinned by the object owner.
  /// JobTable identifiers are the object owner's never-reused job koids, so
  /// the pinned header itself is the lookup evidence. Unknown or retired job
  /// state remains the publication edge's unsupported machine outcome.
  public static func publishJobObject(
    _ jobs: borrowing JobTable,
    object: UnsafePointer<ObjectHeader>,
    request: TaskObjectInformationRequest,
    copyToUser: (UInt64, UnsafeRawBufferPointer) -> Bool
  ) -> ObjectInfoOutcome {
    let objectKoid = unsafe object.pointee.koid
    guard unsafe object.pointee.kind == TarwinKind.job else { return .unsupported }
    return publishJob(jobs, job: objectKoid, request: request, copyToUser: copyToUser)
  }

  /// The object machine has no distinct public answer for missing semantic
  /// state behind an otherwise valid object or for lifecycle composition
  /// corruption. Existing task information ownership reports both as
  /// unsupported rather than confusing them with malformed scalar input, an
  /// invalid handle or a user-memory fault; the exact distinctions remain in
  /// the core publication outcome for the owner that observes them.
  static func machineOutcome(
    _ outcome: TaskObjectInformationCopyOutcome
  ) -> ObjectInfoOutcome {
    switch outcome {
    case .written(let byteCount):
      return .written(byteCount)
    case .outputTooSmall(let required):
      return .bufferTooSmall(required)
    case .copyFault(_):
      return .fault
    case .unknownObject, .scratchTooSmall(_, _), .topicMismatch(_, _), .invalidProcessSnapshot,
      .invalidThreadQoS(_), .inconsistentWireRefusal:
      return .unsupported
    }
  }

  /// Project a staging refusal before any user copy exists. `.staged` is not
  /// a machine outcome by itself; resolution must copy the staged prefix and
  /// then use the copy-outcome projection above.
  static func machineOutcome(
    _ outcome: TaskObjectInformationStageOutcome
  ) -> ObjectInfoOutcome {
    switch outcome {
    case .outputTooSmall(let required):
      return .bufferTooSmall(required)
    case .unknownObject, .scratchTooSmall(_, _), .topicMismatch(_, _), .invalidProcessSnapshot,
      .invalidThreadQoS(_), .inconsistentWireRefusal, .staged(_):
      return .unsupported
    }
  }
}
