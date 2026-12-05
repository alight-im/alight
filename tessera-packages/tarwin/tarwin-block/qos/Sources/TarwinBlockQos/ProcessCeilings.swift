/// One slot of the process I/O-ceiling directory. The storage is the
/// composition's pinned kernel memory, exactly as the scheduler's pending
/// operation slab is: the directory never allocates while a job policy or a
/// block submission is being handled.
///
/// The fields are internal because their links are the directory's
/// invariants. A slot with `process == 0` is empty; for an empty slot
/// `next` is the next empty slot. For a live slot `next` and `previous` are
/// its hash-bucket chain, with `previous == -1` at the bucket head.
/// `terminating` is the condemned-process bit of lifecycle's scheduler/I/O
/// policy: once set it remains set until the exact teardown removal, because
/// a job standing never returns from terminate to run.
public struct BlockQosCeilingSlot {
  var process: UInt64 = 0
  var ioCeiling: UInt8 = 0
  var terminating = false
  var next: Int32 = -1
  var previous: Int32 = -1

  public init() {}
}

/// The fixed-capacity projection of process job I/O ceilings for section
/// 20.2. Lifecycle publication writes it (`apply`), process
/// teardown removes it (`remove`), and block submission reads it through
/// `BlockQosProcessThreading`. It is a separate directory because the
/// scheduler's running-thread answer names the execution context, while the
/// ceiling is process-standing state published by the job/lifecycle side;
/// enforcement is correct only when the two are joined at submission.
///
/// Processes are keyed by their kernel object ID, whose generation makes a
/// removed process's ID distinct from every later occupant of the same
/// object slot. Removal is therefore exact: a stale lifecycle publication
/// cannot lower or raise a future process. Publication of a process that
/// already has a ceiling updates that ceiling even when the table is full;
/// fullness refuses only the admission of a new process projection. A
/// publication whose lifecycle policy is terminating makes the projection
/// unauthenticated at once rather than leaving the condemned process
/// runnable-looking for the bounded interval before teardown removal; the
/// projection itself remains so that exact removal still erases exactly one
/// level-state generation.
///
/// Every mutation and lookup is a hash-bucket operation in caller-pinned
/// storage. No operation scans the process table or the system's process
/// history. The caller serializes the directory with the execution-context
/// reports read beneath it — normally the same serialization that publishes
/// process standing and runs kernel-mediated block submission — so the
/// effective class and ceiling enforcement joins are one machine-state
/// snapshot, not two independently changing answers.
@safe
public struct BlockQosProcessCeilings: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<BlockQosCeilingSlot>
  private let buckets: UnsafeMutableBufferPointer<Int32>
  private var vacantHead: Int32 = -1
  /// Admitted process projections, including terminating ones awaiting
  /// exact teardown removal. Public because capacity admission is part of
  /// the fixed-storage contract a composition validates at boot.
  public private(set) var count = 0
  /// Whether fixed storage ever refused admission of a new process
  /// projection. This is historical boot-capacity evidence, not transient
  /// fullness: consumer protocols such as lifecycle policy publication have
  /// no failure result, so the refusal must remain observable instead of
  /// disappearing into a dropped Boolean. Updates of admitted processes and
  /// later successful admissions do not clear it.
  public private(set) var didOverflow = false

  /// Make a directory over caller-pinned storage. `slots` are initialized
  /// empty (`BlockQosCeilingSlot()`); `buckets` need only be initialized
  /// memory and is reset here, and is at least as wide as the slot table so
  /// even a full directory keeps its mean bucket chain within one entry.
  /// Both remain pinned and exclusive for the directory's lifetime. Nil when
  /// either is empty, the buckets are narrower than the slots, or either is
  /// too wide for the directory's 32-bit links.
  // Invariant: The caller's promise above, taken once. Every index written
  // here is inside the counts just checked.
  public init?(
    slots: UnsafeMutableBufferPointer<BlockQosCeilingSlot>,
    buckets: UnsafeMutableBufferPointer<Int32>
  ) {
    guard !slots.isEmpty, !buckets.isEmpty, buckets.count >= slots.count,
      slots.count <= Int(Int32.max), buckets.count <= Int(Int32.max)
    else { return nil }
    for index in slots.indices where unsafe slots[index].process != 0 { return nil }
    unsafe self.slots = slots
    unsafe self.buckets = buckets
    for index in buckets.indices { unsafe buckets[index] = -1 }
    for index in slots.indices {
      unsafe slots[index].ioCeiling = 0
      unsafe slots[index].terminating = false
      unsafe slots[index].previous = -1
      unsafe slots[index].next = index + 1 < slots.count ? Int32(index + 1) : -1
    }
    vacantHead = slots.isEmpty ? -1 : 0
  }

  /// Multiplication-and-xorshift mixing of the kernel object ID. Process
  /// IDs are kernel-generated rather than client-chosen, but their low bits
  /// can still be a slot sequence; mixing keeps the bucket choice a function
  /// of the whole ID, including its generation bits.
  private static func mixed(_ process: UInt64) -> UInt64 {
    var x = process &* 0x9e37_79b9_7f4a_7c15
    x ^= x >> 29
    x &*= 0xbf58_476d_1ce4_e5b9
    x ^= x >> 32
    return x
  }

  private func bucketIndex(of process: UInt64) -> Int {
    Int(Self.mixed(process) % UInt64(unsafe buckets.count))
  }

  /// The live slot of `process`, if one exists. Empty slots are never on
  /// bucket chains, so the walk touches only projections hashed to the same
  /// bucket, never table capacity or history.
  private func slot(of process: UInt64) -> Int? {
    var at = unsafe buckets[bucketIndex(of: process)]
    while at >= 0 {
      let index = Int(at)
      if unsafe slots[index].process == process { return index }
      at = unsafe slots[index].next
    }
    return nil
  }

  /// The current I/O ceiling projection of `process` for new work, or nil
  /// when lifecycle has not published one, has condemned the process or has
  /// already removed it. Unknown is not the top of the scale: enforcement
  /// has no authenticated job ceiling then, so the threading adapter reports
  /// no thread snapshot at all.
  public func ceiling(forProcess process: UInt64) -> UInt8? {
    guard process != 0, let index = slot(of: process) else { return nil }
    if unsafe slots[index].terminating { return nil }
    return unsafe slots[index].ioCeiling
  }

  /// Publish `process`'s current ceiling and terminating bit. Updating an
  /// existing projection always succeeds; admitting a new one needs an empty
  /// slot. False means the process ID was zero or fixed storage was full,
  /// and nothing was changed. The ceiling is the inherited job ceiling
  /// already computed by the job tree/lifecycle publication; this directory
  /// never walks the job tree on a submission path. Terminating is sticky
  /// until removal: a terminate standing is one-way, so a later stale or
  /// misordered nonterminal publication cannot reauthenticate the process.
  @discardableResult
  public mutating func apply(ioCeiling: UInt8, process: UInt64, terminating: Bool = false) -> Bool {
    guard process != 0 else { return false }
    if let existing = slot(of: process) {
      unsafe slots[existing].ioCeiling = ioCeiling
      if terminating { unsafe slots[existing].terminating = true }
      return true
    }
    guard vacantHead >= 0 else {
      didOverflow = true
      return false
    }
    let index = Int(vacantHead)
    vacantHead = unsafe slots[index].next
    let bucket = bucketIndex(of: process)
    let oldHead = unsafe buckets[bucket]
    unsafe slots[index].process = process
    unsafe slots[index].ioCeiling = ioCeiling
    unsafe slots[index].terminating = terminating
    unsafe slots[index].next = oldHead
    unsafe slots[index].previous = -1
    if oldHead >= 0 { unsafe slots[Int(oldHead)].previous = Int32(index) }
    unsafe buckets[bucket] = Int32(index)
    count += 1
    return true
  }

  /// Remove exactly `process`'s projection after lifecycle teardown accepts
  /// that process generation. False means there was no such projection.
  /// Reinsertion into the empty chain is part of the same serialized edit,
  /// so a later admission never observes a half-unlinked slot.
  @discardableResult
  public mutating func remove(process: UInt64) -> Bool {
    guard process != 0, let index = slot(of: process) else { return false }
    let next = unsafe slots[index].next
    let previous = unsafe slots[index].previous
    if previous >= 0 {
      unsafe slots[Int(previous)].next = next
    } else {
      unsafe buckets[bucketIndex(of: process)] = next
    }
    if next >= 0 { unsafe slots[Int(next)].previous = previous }
    unsafe slots[index].process = 0
    unsafe slots[index].ioCeiling = 0
    unsafe slots[index].terminating = false
    unsafe slots[index].previous = -1
    unsafe slots[index].next = vacantHead
    vacantHead = Int32(index)
    count -= 1
    return true
  }
}

/// One atomic execution-context snapshot for joining scheduler state to a
/// process ceiling. The composition supplies it from the serialization that
/// knows the running thread: the effective class after inheritance,
/// donation, work-interval boost or deadline demotion, and the process that
/// thread belongs to. The pair must be one snapshot for the same reason as
/// `BlockQosThreadReport`: a class of one moment joined to a process or
/// execution identity of another is not an authenticated submission.
public struct BlockQosExecutionReport: Equatable {
  /// Effective class of the executing thread on the `BlockThreadClass`
  /// scale.
  public let effectiveClass: UInt8
  /// Kernel object ID of the process that thread belongs to.
  public let process: UInt64

  public init(effectiveClass: UInt8, process: UInt64) {
    self.effectiveClass = effectiveClass
    self.process = process
  }
}

/// What a kernel composition implements to name the executing thread and
/// its process for a block submission. Implementations are expected to be
/// tiny machine-state reads: the current processor's running context and the
/// process pointer or ID already carried by that context. They do not look
/// up the job ceiling here; the ceiling directory is a separate projection
/// lifecycle can update without taking the scheduler's execution snapshot
/// path apart.
public protocol BlockQosExecutionContext: ~Copyable {
  /// The current execution identity as one serialized snapshot, nil where
  /// no thread exists or the executing context is not attributed to a
  /// process (early boot and kernel-internal contexts can use the volume
  /// fallback through the issuer rule instead).
  mutating func executionReport() -> BlockQosExecutionReport?
}

/// A production threading adapter: joins the composition's execution
/// snapshot to the fixed process-ceiling projection and thereby implements
/// `BlockQosThreading`. The same serialized owner handles lifecycle policy
/// publication (`apply`), teardown (`remove`) and submissions
/// (`threadReport`), so a ceiling update cannot be interleaved halfway
/// through a report. The adapter stores no cached answer: every submission
/// reads the execution context and the directory again.
public struct BlockQosProcessThreading<Context: BlockQosExecutionContext & ~Copyable>:
  BlockQosThreading, ~Copyable
{
  /// The composition's execution snapshot source. It remains public because
  /// the owner can need the same context for adjacent scheduler-mediated
  /// decisions; QoS enforcement never interprets it beyond one report.
  public var context: Context
  private var ceilings: BlockQosProcessCeilings

  public init(context: consuming Context, ceilings: consuming BlockQosProcessCeilings) {
    self.context = context
    self.ceilings = ceilings
  }

  /// Projections now live in this threading adapter. The process count is
  /// the count of admitted projections, not historical publications.
  public var processCount: Int { ceilings.count }

  /// Whether fixed ceiling storage ever refused admission of a new process.
  /// Compositions inspect this after lifecycle worker drains; a true value is
  /// a capacity-contract failure and never means another projection was
  /// displaced or corrupted.
  public var didOverflow: Bool { ceilings.didOverflow }

  /// Publish or replace the job I/O ceiling and terminating bit of one
  /// process. False is fixed-capacity refusal (or process ID zero) and means
  /// the composition must not let that process's mediated block submissions
  /// authenticate a ceiling it does not have. A terminating publication
  /// unauthenticates new client work immediately; kernel-internal teardown
  /// work still uses the issuer rule's documented threadless fallback.
  @discardableResult
  public mutating func apply(ioCeiling: UInt8, process: UInt64, terminating: Bool = false) -> Bool {
    ceilings.apply(ioCeiling: ioCeiling, process: process, terminating: terminating)
  }

  /// Remove the process projection after its generation's lifecycle
  /// teardown. False means the projection was absent.
  @discardableResult
  public mutating func remove(process: UInt64) -> Bool {
    ceilings.remove(process: process)
  }

  /// One fresh enforcement snapshot. If either half is absent there is no
  /// authenticated thread report: an execution context without a process, or
  /// a process without a published ceiling, or one lifecycle has condemned,
  /// must not inherit a stale or default ceiling. Kernel-internal issuer
  /// paths use their documented volume fallback only where the composition
  /// has no authenticated thread at all, which includes teardown work still
  /// running after the terminating policy arrived.
  public mutating func threadReport() -> BlockQosThreadReport? {
    guard let execution = context.executionReport(),
      let ceiling = ceilings.ceiling(forProcess: execution.process)
    else { return nil }
    return BlockQosThreadReport(
      effectiveClass: execution.effectiveClass, ioCeiling: ceiling)
  }
}
