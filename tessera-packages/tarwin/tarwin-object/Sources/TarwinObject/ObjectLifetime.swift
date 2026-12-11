/// Exact destruction-edge evidence of one object. Every count is over the
/// population that was still live when the edge began: operations cancelled
/// in registration order, observers drained in arming order, and among those
/// observers the ones whose repeating completion was already posted but not
/// yet taken. The in-flight count is destruction evidence, never an error:
/// those operations' terminal reporting is owned by the queued completion,
/// and no second terminal packet may be synthesized for them.
public struct ObjectDestructionEvidence: Equatable, Sendable {
  public let operationsCancelled: Int
  public let observersDrained: Int
  public let repeatingCompletionsInFlight: Int
  @_semantics("tarwin.context.any")
  public init(
    operationsCancelled: Int, observersDrained: Int, repeatingCompletionsInFlight: Int
  ) {
    self.operationsCancelled = operationsCancelled
    self.observersDrained = observersDrained
    self.repeatingCompletionsInFlight = repeatingCompletionsInFlight
  }
}

/// Exact close-edge evidence of one object. Both counts are over operations
/// still live when the object half of the close lane began: synchronous or
/// otherwise registered operations first, then asynchronous signal waits. The
/// counts are evidence, never an error; a close often has nothing to cancel.
public struct ObjectHandleCloseEvidence: Equatable, Sendable {
  public let operationsCancelled: Int
  public let observersCancelled: Int
  @_semantics("tarwin.context.any")
  public init(operationsCancelled: Int, observersCancelled: Int) {
    self.operationsCancelled = operationsCancelled
    self.observersCancelled = observersCancelled
  }
}

/// The result of reversing one accounted object's fixed memory charge at its
/// storage-reclamation edge. The failure cases are lifecycle or corruption
/// evidence rather than retryable allocation outcomes: a live object is still
/// referenced, an already reclaimed object would double-release memory, and a
/// missing owner means the job registry allowed charged memory to outlive the
/// job key that removal rules are supposed to preserve.
public enum ObjectMemoryReclamation: Equatable, Sendable {
  /// The header was constructed outside job memory accounting and carries no
  /// charge. This is valid for legacy and kernel-owned objects, but nothing
  /// was reversed.
  case unaccounted
  /// The final object-reference transition has not happened. Object memory is
  /// still live type-specific state, not storage ready for accounting release.
  case objectLive
  /// This exact header already won its memory-reclamation edge.
  case alreadyReclaimed
  /// The charged owner job cannot be resolved. Because job removal is refused
  /// while kernel-memory charges stand, this is fixed-metadata corruption.
  case ownerMissing
  /// The owner resolved but its accounting no longer contains the exact
  /// charge. This is likewise corruption evidence and the charge is not retried.
  case inconsistent
  /// Exactly this many bytes were released back through the owning job's
  /// ancestry. The payload is evidence of the charge whose reversal completed;
  /// it is not a tunable size contract.
  case released(UInt64)
}

/// The lifetime composition edges of one kernel object, joining the header's
/// signal word with the object-owned observer list and in-flight operation
/// registry. Tarwin §9.1 makes the object the owner of its signal state, its
/// observers and the cancellation of the operations in flight through it, and
/// LibTessera §3.4/§3.5 make signal publication, observer arming and terminal
/// cancellation exact rather than best-effort. The primitive sets already
/// implement each half; these edges exist so a composition cannot use them
/// incorrectly:
///
/// * Observer arming and repeating re-evaluation must be evaluated against
///   the signal word current under the object lock. Handing the word in as a
///   caller-read argument admits a composition that reads it outside the lock
///   or before another publication under the same lock; reading it inside the
///   edge makes the correct evaluation the only evaluation.
/// * Signal publication is one edge: the word update and the arming-order
///   observer delivery are ordered together because both happen inside the
///   same call under the object lock the caller already holds.
/// * Destruction is one terminal edge with a fixed order: in-flight
///   operations complete Cancelled in registration order first, then
///   observers are drained in arming order. The order is arbitrary where the
///   specification is silent and is pinned here so shutdown evidence is
///   deterministic and identical across compositions (decision OL-001).
///
/// Locking stays outside exactly as with the underlying sets: every function
/// is called under the same object lock that serializes signal-word
/// publication and operation admission, and none of them allocates, sleeps or
/// reenters the object. Posting sinks only enqueue completion evidence.
public enum ObjectLifetime {
  /// Overflow-checked complete accounted size of one object whose header is
  /// accompanied by `additionalBytes` of fixed type-specific memory with the
  /// same lifetime. The header stride is always included exactly once. Memory
  /// independently owned by another object — most importantly a Memory object
  /// backing a ring or buffer — is not part of this sum; it keeps its own
  /// lifetime and accounting owner.
  @_semantics("tarwin.context.any")
  public static func accountedObjectBytes(additionalBytes: UInt64) -> UInt64? {
    let headerBytes = UInt64(MemoryLayout<ObjectHeader>.stride)
    guard additionalBytes <= UInt64.max - headerBytes else { return nil }
    return headerBytes + additionalBytes
  }

  /// Construct one object header only after its complete fixed memory charge
  /// has been admitted by the owning job and every ancestor. Charging happens
  /// before identity issuance so a job-ceiling refusal spends neither memory
  /// nor a never-reused koid. If header construction nevertheless refuses the
  /// kind, rights or identity, the just-admitted charge is reversed before the
  /// nil result, leaving no half-created accounting edge.
  ///
  /// `additionalBytes` is the fixed type-specific memory whose lifetime is
  /// exactly this object's: operation slots, observer slots, object-specific
  /// state and any registry occupation not otherwise charged. Variable user
  /// memory and memory owned by another object must not be folded into it.
  /// The returned header immutably carries the complete charged size so the
  /// terminal reclamation edge cannot pair the object with a different byte
  /// count supplied later by the object kind.
  ///
  /// The caller holds the job tree's mutation serialization for both this
  /// creation edge and the matching reclamation edge. Job removal is already
  /// refused while a charge stands, so the owning job key remains resolvable
  /// until `reclaimMemory` reverses the charge even when the job was killed.
  @_semantics("tarwin.context.any")
  public static func createAccountedHeader(
    source: borrowing KoidSource,
    tree: borrowing JobTree,
    ownerJob: UInt64,
    kind: UInt32,
    maximumRights: UInt64,
    additionalBytes: UInt64
  ) -> ObjectHeader? {
    var admissionRefused = false
    return createAccountedHeader(
      source: source, tree: tree, ownerJob: ownerJob, kind: kind,
      maximumRights: maximumRights, additionalBytes: additionalBytes,
      memoryAdmissionRefused: &admissionRefused)
  }

  /// Accounted creation with the admission failure distinguished from fixed
  /// input or identity refusal. Object-layer constructors whose public result
  /// has separate memory and identity evidence use this form; callers of the
  /// public shorthand deliberately keep the two refusal classes collapsed.
  // Invariant: as the public creation edge above. The outgoing boolean is
  // meaningful only when the result is nil.
  @_semantics("tarwin.context.any")
  static func createAccountedHeader(
    source: borrowing KoidSource,
    tree: borrowing JobTree,
    ownerJob: UInt64,
    kind: UInt32,
    maximumRights: UInt64,
    additionalBytes: UInt64,
    memoryAdmissionRefused: inout Bool
  ) -> ObjectHeader? {
    memoryAdmissionRefused = false
    guard let bytes = accountedObjectBytes(additionalBytes: additionalBytes) else { return nil }
    guard let owner = tree.key(ofKoid: ownerJob),
      tree.chargeKernelMemory(owner, bytes: bytes)
    else {
      memoryAdmissionRefused = true
      return nil
    }
    if let header = ObjectHeader(
      source: source, ownerJob: ownerJob, kind: kind,
      maximumRights: maximumRights, chargedKernelMemory: bytes)
    {
      return header
    }
    precondition(tree.unchargeKernelMemory(owner, bytes: bytes))
    return nil
  }

  /// Reverse the exact memory charge carried by one terminally released
  /// object at its storage-reclamation edge. This is deliberately separate
  /// from `release`: the final-release winner still has to drain operations,
  /// observers and type-specific state before the fixed memory can leave the
  /// owning job's accounting. The header's atomic reclamation guard makes the
  /// reversal exactly once even if a corrupt retirement lane retries it.
  ///
  /// `.unaccounted` is a valid answer for legacy or kernel-owned uncharged
  /// objects. Every other refusal is lifecycle or corruption evidence and no
  /// byte count is changed; corruption consumes the exactly-once edge rather
  /// than inviting a retry that could double-release memory after repair.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func reclaimMemory(
    of header: borrowing ObjectHeader,
    in tree: borrowing JobTree
  ) -> ObjectMemoryReclamation {
    let bytes = header.chargedKernelMemory
    guard bytes != 0 else { return .unaccounted }
    guard header.released else { return .objectLive }
    guard header.beginMemoryReclamation() else { return .alreadyReclaimed }
    guard let owner = tree.key(ofKoid: header.ownerJob) else { return .ownerMissing }
    guard tree.unchargeKernelMemory(owner, bytes: bytes) else { return .inconsistent }
    return .released(bytes)
  }

  /// Publish one signal change as a single edge: the word update is
  /// immediately followed by arming-order observer delivery against the exact
  /// word this update produced. Returns the published word. Masks are
  /// validated by the operation the caller is performing; this edge does not
  /// interpret signal bits.
  @_semantics("tarwin.context.any")
  public static func publishSignals(
    header: borrowing ObjectHeader,
    observers: borrowing SignalObserverSet,
    clear: UInt32, set: UInt32,
    post: (SignalPosting) -> Void
  ) -> UInt32 {
    let word = header.updateSignals(clear: clear, set: set)
    observers.signalChanged(word, post: post)
    return word
  }

  /// Arm one observer, evaluated against the signal word current under the
  /// object lock at the instant of arming. The requested mask is first
  /// validated against the centralized signal vocabulary of the header's exact
  /// kind; foreign and reserved bits never occupy observer capacity. A
  /// level-triggered mode that is already satisfied completes or posts within
  /// this edge exactly as the underlying set defines; edge-triggered observers
  /// snapshot this word as already observed.
  // Invariant: A port address is an opaque token here: stored, compared with
  // nil and handed back to the caller's callback, never followed.
  @_semantics("tarwin.context.any")
  public static func armObserver(
    header: borrowing ObjectHeader,
    observers: borrowing SignalObserverSet,
    signals: UInt32, mode: SignalWaitMode,
    port: UnsafeRawPointer?, key: UInt64,
    post: (SignalPosting) -> Void
  ) -> SignalObserverArm {
    guard TarwinObjectSignals.waitMaskValid(kind: header.kind, signals: signals)
    else { return .invalid }
    return unsafe observers.arm(
      signals: signals, mode: mode, port: port, key: key,
      currentSignals: header.signals, post: post)
  }

  /// Arm one userspace asynchronous wait with the exact process/handle
  /// capability that admitted it, evaluated against the signal word current
  /// under the object lock. This is the correct `Object.waitAsync` edge:
  /// capability invalidation can later select precisely this wait, while a
  /// duplicate capability remains live.
  // Invariant: A port address is an opaque token here: stored, compared with
  // nil and handed back to the caller's callback, never followed.
  @_semantics("tarwin.context.any")
  public static func armOwnedObserver(
    header: borrowing ObjectHeader,
    observers: borrowing SignalObserverSet,
    signals: UInt32, mode: SignalWaitMode,
    port: UnsafeRawPointer?, key: UInt64,
    handleOwner: UInt64, handle: UInt64,
    post: (SignalPosting) -> Void
  ) -> SignalObserverArm {
    guard TarwinObjectSignals.waitMaskValid(kind: header.kind, signals: signals)
    else { return .invalid }
    return unsafe observers.armOwned(
      signals: signals, mode: mode, port: port, key: key,
      handleOwner: handleOwner, handle: handle,
      currentSignals: header.signals, post: post)
  }

  /// Acknowledge a taken repeating completion against the live signal word.
  /// Only this exact pairing implements LibTessera's "one each time the last
  /// was taken and it still is": the still-is half is the word under the
  /// object lock now, not a word the caller sampled earlier.
  @_semantics("tarwin.context.any")
  public static func observerCompletionTaken(
    header: borrowing ObjectHeader,
    observers: borrowing SignalObserverSet,
    ticket: SignalObserverTicket,
    post: (SignalPosting) -> Void
  ) -> SignalObserverAcknowledge {
    observers.completionTaken(ticket, currentSignals: header.signals, post: post)
  }

  /// The one terminal edge of the object. The caller has already made the
  /// object unreachable for new admissions and arming and holds the object
  /// lock that orders both registries; the final-release winner is unique, so
  /// this edge runs exactly once in the object's lifetime.
  ///
  /// Order: every still-in-flight operation is terminal-published Cancelled
  /// in registration order first, then every still-armed observer is drained
  /// in arming order. Cancellation precedes observer draining because the
  /// Cancelled completion is the object's answer to work it admitted, the
  /// primary terminal rule of §9.1, while observer draining is the terminal
  /// edge of the object's signal state, which no longer exists once the
  /// object is gone. Inside each half the specification's ordering is exact;
  /// across the halves the choice is fixed so every composition produces
  /// identical shutdown evidence (decision OL-001).
  ///
  /// A drained observer whose repeating completion is still in flight is
  /// reported through `postObserverEnd` with `completionInFlight` set, and
  /// counted in the evidence: the queued completion owns that wait's
  /// terminal reporting, and the composition must not synthesize a second
  /// terminal packet for it.
  // Invariant: Port addresses are opaque tokens here: stored, compared with
  // nil and handed back to the caller's callbacks, never followed.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func destroy(
    header: borrowing ObjectHeader,
    observers: borrowing SignalObserverSet,
    operations: borrowing ObjectOperationCancellationSet,
    postCompletion: (ObjectOperationCompletion) -> Void,
    postObserverEnd: (SignalObserverEnd) -> Void
  ) -> ObjectDestructionEvidence {
    // The final-release winner is the only correct driver of this edge; a
    // composition that destroys a still-referenced object would cancel
    // operations whose capabilities are still live. This assertion is the
    // debug-build evidence of that contract and costs the kernel's optimized
    // build nothing.
    assert(header.released)
    var operationsCancelled = 0
    operations.drain { completion in
      operationsCancelled += 1
      postCompletion(completion)
    }
    var observersDrained = 0
    var repeatingCompletionsInFlight = 0
    observers.drain { end in
      observersDrained += 1
      if end.completionInFlight { repeatingCompletionsInFlight += 1 }
      postObserverEnd(end)
    }
    return ObjectDestructionEvidence(
      operationsCancelled: operationsCancelled,
      observersDrained: observersDrained,
      repeatingCompletionsInFlight: repeatingCompletionsInFlight)
  }

  /// Cancel every still-in-flight operation admitted through exactly one
  /// process/handle pair, the object half of LibTessera §3.5's close lane.
  /// This edge exists beside the revoking table's exact route propagation:
  /// the table edge selects the object and withdraws the capability, and this
  /// edge performs the cancellation inside the object lock with the exactness
  /// the object registry already provides. Returns the number of operations
  /// cancelled. Handle close invalidates before the handle reference is
  /// dropped; transfer invalidation is not close and must not use this lane.
  // Invariant: Port addresses are opaque tokens here: stored, compared with
  // nil and handed back to the caller's callbacks, never followed.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func closeHandle(
    operations: borrowing ObjectOperationCancellationSet,
    owner: UInt64, handle: UInt64,
    postCompletion: (ObjectOperationCompletion) -> Void
  ) -> Int {
    var cancelled = 0
    operations.cancelHandle(owner: owner, handle: handle) { completion in
      cancelled += 1
      postCompletion(completion)
    }
    return cancelled
  }

  /// The complete object half of close revocation for one exact
  /// process/handle pair. The caller has already invalidated the handle in
  /// the table edge and routed to this object; beneath this object lock the
  /// edge cancels registered operations in registration order first and then
  /// drains owned asynchronous waits in arming order. The order mirrors the
  /// terminal destruction edge: registered operation cancellation is the
  /// object's direct answer to admitted work, while observer draining is the
  /// signal-wait half of the same close. Keeping both in one edge prevents a
  /// composition from cancelling one registry and forgetting the other.
  // Invariant: Port addresses are opaque tokens here: stored, compared with
  // nil and handed back to the caller's callbacks, never followed.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func closeHandleOperationsAndObservers(
    operations: borrowing ObjectOperationCancellationSet,
    observers: borrowing SignalObserverSet,
    owner: UInt64, handle: UInt64,
    postCompletion: (ObjectOperationCompletion) -> Void,
    postObserverEnd: (SignalObserverEnd) -> Void
  ) -> ObjectHandleCloseEvidence {
    var operationsCancelled = 0
    operations.cancelHandle(owner: owner, handle: handle) { completion in
      operationsCancelled += 1
      postCompletion(completion)
    }
    var observersCancelled = 0
    _ = observers.cancelHandle(owner: owner, handle: handle) { end in
      observersCancelled += 1
      postObserverEnd(end)
    }
    return ObjectHandleCloseEvidence(
      operationsCancelled: operationsCancelled,
      observersCancelled: observersCancelled)
  }

  /// Cancel every still-armed asynchronous wait admitted through exactly one
  /// process/handle pair. This is the observer half of the same close lane as
  /// `closeHandle(operations:...)`: the revoking table edge selects the object
  /// and invalidates the capability before either registry is scanned, while
  /// this edge runs beneath the object lock and reports the drained observer
  /// ends so the composition can publish Cancelled or transfer in-flight
  /// completion ownership exactly once. Replacement and transfer must not use
  /// this close-only lane for rights they did not withdraw.
  // Invariant: Port addresses are opaque tokens here: stored, compared with
  // nil and handed back to the caller's callback, never followed.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func closeHandleObservers(
    observers: borrowing SignalObserverSet,
    owner: UInt64, handle: UInt64,
    postObserverEnd: (SignalObserverEnd) -> Void
  ) -> Int {
    var cancelled = 0
    _ = observers.cancelHandle(owner: owner, handle: handle) { end in
      cancelled += 1
      postObserverEnd(end)
    }
    return cancelled
  }
}
