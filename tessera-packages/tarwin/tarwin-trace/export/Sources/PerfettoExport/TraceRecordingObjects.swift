import TarwinTrace

// The trace-service join of recording control and canonical user-ring object
// associations. `TraceRecordingControl` decides which shared categories and
// kernel classes are enabled; `PerfettoTraceEvidence` decides how live rings
// are drained. Neither fact is useful without the other: a recording with no
// attached rings produces no user evidence, while attached rings with no
// recording only consume service slots. This type owns the service-side
// association directory and makes adoption and withdrawal exact across
// overlapping recordings.

/// Why a canonical per-thread ring association cannot enter the recording
/// service directory.
public enum PerfettoTraceRecordingPublicationError: Equatable, Sendable, Error {
  /// Thread or memory-object identity is zero, or the mapping is not a
  /// canonical `TUTR` ring. Nothing changed.
  case invalidAssociation
  /// The thread already has a published association. One execution stream
  /// must never be split across two rings or export tracks.
  case duplicateThread
  /// The same memory-object identity or mapping base is already published
  /// for another association.
  case duplicateObject
  /// The service's fixed association directory is full.
  case capacity
  /// A recording is active and the export pump could not attach the ring.
  /// The association was not published, so the thread's composition may keep
  /// the ring private or close it rather than lose evidence silently.
  case attachmentUnavailable
}

/// Why a recording could not start as one atomic control-plus-attachment
/// operation.
public enum PerfettoTraceRecordingStartError: Equatable, Sendable, Error {
  /// `TraceRecordingControl` refused the selection or had no recording slot.
  case recording(TraceRecordingStartError)
  /// The export pump could not attach every already published ring. The
  /// recording was stopped again and every partial attachment withdrawn, so
  /// neither the gate nor the user bitmap remains changed.
  case attachmentUnavailable
}

/// Object and mapping ownership returned when a ring association leaves the
/// service directory. This is service bookkeeping, not destruction: the
/// caller still owns the Memory handle and mapping lifetime and must unmap or
/// recycle them through the composition that created them.
public struct PerfettoTraceRecordingObjectWithdrawal: @unchecked Sendable {
  public let thread: UInt64
  public let memoryObject: UInt64
  public let mapping: UnsafeMutableRawBufferPointer
}

private final class PerfettoTraceRecordingRing {
  let thread: UInt64
  let memoryObject: UInt64
  let mappingBase: UInt
  let mapping: UnsafeMutableRawBufferPointer
  var attachment: PerfettoTraceEvidenceUserToken?

  init(
    thread: UInt64, memoryObject: UInt64, mappingBase: UInt,
    mapping: UnsafeMutableRawBufferPointer, attachment: PerfettoTraceEvidenceUserToken?
  ) {
    self.thread = thread
    self.memoryObject = memoryObject
    self.mappingBase = mappingBase
    self.mapping = mapping
    self.attachment = attachment
  }
}

/// Fixed-capacity service directory of canonical user trace ring objects,
/// joined with recording start/stop.
///
/// Publication and withdrawal represent the object association the thread
/// runtime and kernel composition already authenticated. `memoryObject` must
/// be a nonzero boot-unique Memory-object identity supplied by that
/// composition (or an equally unique service-handle identity where object
/// identity is intentionally hidden); it is never read from writable ring
/// bytes. The mapping is validated as a canonical ring before publication.
///
/// While no recording is active, publication only enters the directory. The
/// first successful recording start adopts every published ring into
/// `PerfettoTraceEvidence`; overlapping recordings share those attachments;
/// stopping the last active recording withdraws every attachment while
/// leaving the object associations published for a later recording. A ring
/// published during an active recording either attaches immediately or the
/// publication is refused as a whole. Thus enabled user categories never
/// write rings the service has silently omitted, and overlapping recordings
/// never duplicate one thread's evidence track.
///
/// The value is noncopyable because export attachment ownership is exact: two
/// service states must never believe they own the same ring token or withdraw
/// it twice. All mutations are serialized by the service. Lookup is by thread identity,
/// object identity or mapping base in fixed-capacity hash directories; no
/// operation scans recording history or empty export slots. Adoption at the
/// first start and withdrawal at the last stop are necessarily proportional
/// to the number of live rings they adopt or withdraw, not to directory
/// capacity or machine history.
public struct PerfettoTraceRecordingObjects: ~Copyable {
  /// Maximum simultaneous ring associations in this service composition.
  public let capacity: Int
  private var rings: [UInt64: PerfettoTraceRecordingRing]
  private var threadsByMappingBase: [UInt: UInt64]
  private var memoryObjects: Set<UInt64>
  private var exportAttachmentCount = 0
  /// Recordings started through this value and not yet stopped. Direct use
  /// of the underlying `TraceRecordingControl` outside this value violates
  /// the composition contract because attachment reference counting would no
  /// longer match recording overlap.
  public private(set) var activeRecordingCount = 0

  /// Create an empty directory. Zero is a valid restrictive composition: no
  /// per-thread ring association can be published. Nil for a negative or
  /// unreasonably large capacity; the machine-independent ceiling keeps a
  /// corrupt composition argument from becoming an unbounded allocation.
  public init?(capacity: Int) {
    guard capacity >= 0, capacity <= 1_048_576 else { return nil }
    self.capacity = capacity
    rings = [:]
    threadsByMappingBase = [:]
    memoryObjects = []
    rings.reserveCapacity(capacity)
    threadsByMappingBase.reserveCapacity(capacity)
    memoryObjects.reserveCapacity(capacity)
  }

  /// Currently published ring-object associations, whether or not a recording
  /// is active.
  public var publishedRingCount: Int { rings.count }

  /// Rings currently adopted by the export pump.
  public var attachedRingCount: Int { exportAttachmentCount }

  /// Whether `thread` currently has a published ring association.
  public func published(thread: UInt64) -> Bool { rings[thread] != nil }

  /// Whether `thread`'s published ring is currently attached to export.
  public func attached(thread: UInt64) -> Bool { rings[thread]?.attachment != nil }

  /// The export token of `thread`'s attached ring. Nil when there is no
  /// association or no active recording has adopted it.
  public func token(thread: UInt64) -> PerfettoTraceEvidenceUserToken? {
    rings[thread]?.attachment
  }

  /// The authenticated memory-object identity published for `thread`, or nil
  /// when no association exists. This is lookup evidence only; ownership moves
  /// solely through withdrawal.
  public func memoryObject(thread: UInt64) -> UInt64? {
    rings[thread]?.memoryObject
  }

  /// The service mapping published for `thread`, or nil when no association
  /// exists. The caller must independently preserve the mapping lifetime;
  /// this lookup does not extend it.
  public func mapping(thread: UInt64) -> UnsafeMutableRawBufferPointer? {
    rings[thread]?.mapping
  }

  /// Publish one canonical ring association. When at least one recording is
  /// active the ring is adopted by export before the publication becomes
  /// visible; failure of that adoption is failure of the whole publication.
  /// The caller keeps the object handle and mapping alive until withdrawal.
  @discardableResult
  public mutating func publishUserTraceRing(
    mapping: UnsafeMutableRawBufferPointer,
    thread: UInt64,
    memoryObject: UInt64,
    evidence: inout PerfettoTraceEvidence
  ) -> Result<Void, PerfettoTraceRecordingPublicationError> {
    guard thread != 0, memoryObject != 0,
      let base = mapping.baseAddress,
      UserTraceRingView(mapping: mapping) != nil
    else { return .failure(.invalidAssociation) }
    guard rings[thread] == nil else { return .failure(.duplicateThread) }
    let mappingBase = UInt(bitPattern: base)
    guard threadsByMappingBase[mappingBase] == nil, !memoryObjects.contains(memoryObject)
    else { return .failure(.duplicateObject) }
    guard rings.count < capacity else { return .failure(.capacity) }

    var attachment: PerfettoTraceEvidenceUserToken?
    if activeRecordingCount != 0 {
      guard let token = evidence.attachUserTraceThread(mapping: mapping, thread: thread)
      else { return .failure(.attachmentUnavailable) }
      attachment = token
      exportAttachmentCount += 1
    }
    rings[thread] = PerfettoTraceRecordingRing(
      thread: thread, memoryObject: memoryObject, mappingBase: mappingBase,
      mapping: mapping, attachment: attachment)
    threadsByMappingBase[mappingBase] = thread
    memoryObjects.insert(memoryObject)
    return .success(())
  }

  /// Withdraw the exact association of `thread`. The ring's export attachment
  /// is retired first, so no writable user bytes remain reachable through the
  /// service after the object composition begins teardown. Nil means the
  /// thread has no published association or the caller violated the exclusive
  /// composition contract by detaching its export ring directly.
  @discardableResult
  public mutating func withdrawUserTraceRing(
    thread: UInt64,
    evidence: inout PerfettoTraceEvidence
  ) -> PerfettoTraceRecordingObjectWithdrawal? {
    guard let ring = rings[thread] else { return nil }
    if let attachment = ring.attachment {
      guard evidence.detachUserTrace(attachment) else { return nil }
      ring.attachment = nil
      exportAttachmentCount -= 1
    }
    rings[thread] = nil
    threadsByMappingBase[ring.mappingBase] = nil
    memoryObjects.remove(ring.memoryObject)
    return PerfettoTraceRecordingObjectWithdrawal(
      thread: ring.thread, memoryObject: ring.memoryObject, mapping: ring.mapping)
  }

  /// Start a recording and, when it is the first active recording, adopt
  /// every published ring into export. Adoption failure is rolled back as one
  /// atomic operation: partial export attachments are detached and the
  /// recording control token is stopped before the error is returned.
  public mutating func startRecording(
    control: inout TraceRecordingControl,
    kernelCount: Int,
    kernelKind: (Int) -> TraceKind?,
    userCount: Int,
    userHash: (Int) -> UInt64,
    gate: borrowing KernelTraceGate,
    evidence: inout PerfettoTraceEvidence
  ) -> Result<TraceRecordingToken, PerfettoTraceRecordingStartError> {
    let started = control.start(
      kernelCount: kernelCount, kernelKind: kernelKind,
      userCount: userCount, userHash: userHash, gate: gate)
    guard case .success(let token) = started else {
      guard case .failure(let error) = started else { return .failure(.recording(.invalidSelection)) }
      return .failure(.recording(error))
    }

    if activeRecordingCount == 0 {
      var adopted: [UInt64] = []
      var failure = false
      for (thread, ring) in rings {
        guard ring.attachment == nil else {
          failure = true
          break
        }
        guard let attachment = evidence.attachUserTraceThread(
          mapping: ring.mapping, thread: thread)
        else {
          failure = true
          break
        }
        ring.attachment = attachment
        exportAttachmentCount += 1
        adopted.append(thread)
      }
      if failure {
        for thread in adopted {
          guard let ring = rings[thread], let attachment = ring.attachment,
            evidence.detachUserTrace(attachment)
          else { continue }
          ring.attachment = nil
          exportAttachmentCount -= 1
        }
        _ = control.stop(token, gate: gate)
        return .failure(.attachmentUnavailable)
      }
    }
    activeRecordingCount += 1
    return .success(token)
  }

  /// Stop exactly the recording `token` names. When it is the last active
  /// recording every ring attachment is withdrawn; the ring object
  /// associations themselves remain published so a later recording can adopt
  /// the same threads without rebuilding their Memory objects. False means a
  /// stale token, no such active recording, or external interference with the
  /// export attachments this value owns.
  @discardableResult
  public mutating func stopRecording(
    _ token: TraceRecordingToken,
    control: inout TraceRecordingControl,
    gate: borrowing KernelTraceGate,
    evidence: inout PerfettoTraceEvidence
  ) -> Bool {
    guard activeRecordingCount != 0, control.stop(token, gate: gate) else { return false }
    activeRecordingCount -= 1
    guard activeRecordingCount == 0 else { return true }
    var exact = true
    for ring in rings.values {
      guard let attachment = ring.attachment else { continue }
      if evidence.detachUserTrace(attachment) {
        ring.attachment = nil
        exportAttachmentCount -= 1
      } else {
        // External detachment is outside the composition contract. Even in
        // that damaged state, attempt every other withdrawal rather than
        // leaving additional rings reachable through export.
        exact = false
      }
    }
    return exact
  }
}
