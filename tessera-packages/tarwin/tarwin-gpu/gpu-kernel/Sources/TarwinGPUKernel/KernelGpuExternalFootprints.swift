import Synchronization
import TarwinCallKernel
import TarwinObject
import TarwinSync

/// One process's fixed external-footprint terms.
///
/// Owner zero is the GPU term. The remaining seven slots are the kernel
/// composition's assignments for other external owners; the table itself
/// does not interpret them. Terms are complete level-state byte counts,
/// never deltas. Their sum is saturated rather than allowed to wrap into a
/// smaller footprint.
@safe
public struct GpuExternalFootprintRecord {
  // All under the table's gate. The never-reused koid of the process object,
  // zero when the record is free.
  fileprivate var process: UInt64 = 0
  fileprivate var terms = InlineArray<8, UInt64>(repeating: 0)
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The atomic lifecycle edge beneath external-footprint aggregation.
///
/// `bytes` is the complete saturated sum of every external owner term of
/// `process`, never one owner's term and never a delta. `oldBytes` is the
/// complete committed aggregate the candidate replaces. The implementation
/// is the kernel composition's lifecycle adapter: it owns the preflight,
/// serialization or compensation needed to make the answer atomic before it
/// publishes through lifecycle's external-footprint edge; when lifecycle
/// exposes only level-state publication, `oldBytes` is the exact value a
/// compensation publication must restore before answering refusal. `.charged`
/// means the exact aggregate is lifecycle's current external term.
/// `.overLimit` means the previously published aggregate remains intact for
/// the still-live process. `.clientExiting` means the process's footprint
/// owner itself is gone, so termination rather than a rollback is what
/// retires its bytes. The sink is called under the aggregation table's gate,
/// must not sleep, and must not reenter the table.
public protocol GpuExternalFootprintSink {
  @_semantics("tarwin.context.any")
  func publishExternalFootprint(
    of process: UnsafeMutablePointer<ProcessCallState>, replacing oldBytes: UInt64, to bytes: UInt64
  ) -> DeviceMemoryCharge
}

/// The fixed owner of the external-footprint sum behind GPU memory charging
/// (Tarwin §13.13, §22.1 rule 2, decision TA-015).
///
/// `KernelGpuFootprints` owns the GPU term. Lifecycle owns the whole process
/// footprint and accepts external memory only as one aggregate term. This
/// table is the missing serialization point between them: every external
/// owner publishes a complete per-owner term here, the table replaces exactly
/// that owner's bytes, and the sink is invoked with the whole sum before any
/// update is committed. A refusal therefore cannot drop another owner's term
/// or expose half of the caller's update.
///
/// Records are keyed by the never-reused process koid in a bounded
/// open-addressed table. Storage is caller-pinned, a power of two and at
/// least twice the number of processes that can exist; one slot is always
/// left empty so lookup terminates. Publication, termination and lookup are
/// constant probes rather than scans of processes. The table does not know
/// lifecycle types, so it remains below task lifecycle in the dependency
/// order; the kernel image supplies the lifecycle sink.
///
/// Locks, outermost first: an external owner's lock (for GPU memory, the
/// device-space and GPU-footprint locks described by `KernelGpuFootprints`),
/// the gate here, then lifecycle/job-tree serialization beneath the sink.
/// Nothing here sleeps or allocates. The sink runs under the gate because
/// the sum must not change between its atomic decision and the commit; sink
/// implementations must preserve that order and never call back into this
/// table.
@safe
public struct KernelGpuExternalFootprints: ~Copyable, @unchecked Sendable {
  /// Owner slots in one record. Slot zero is the GPU term; slots one through
  /// seven are composition-assigned external owners.
  public static var ownerSlots: Int {
    @_semantics("tarwin.context.any") get { 8 }
  }
  /// The owner slot `GpuExternalFootprintPublisher` uses for GPU memory.
  public static var gpuOwner: UInt8 {
    @_semantics("tarwin.context.any") get { 0 }
  }

  private let records: UnsafeMutablePointer<GpuExternalFootprintRecord>
  private let mask: Int
  private let gate = KernelSpinLock()
  // Under the gate; readable outside it only as a conservative count.
  private let used = Atomic<Int>(0)

  /// `records` is pinned storage reached only through this table. Its count
  /// is a power of two, at least two, and (by the composition's sizing
  /// contract) at least twice the number of processes that can exist.
  // Invariant: The caller's promise above, taken once. Every index formed
  // below is masked into the checked count.
  @_semantics("tarwin.context.any")
  public init?(records storage: UnsafeMutableBufferPointer<GpuExternalFootprintRecord>) {
    guard let records = storage.baseAddress, storage.count >= 2,
      storage.count & (storage.count - 1) == 0
    else { return nil }
    unsafe self.records = records
    mask = storage.count - 1
    unsafe storage.initialize(repeating: GpuExternalFootprintRecord())
  }

  /// Processes with at least one nonzero external term.
  public var recordCount: Int {
    @_semantics("tarwin.context.any") get { used.load(ordering: .acquiring) }
  }

  @_semantics("tarwin.context.any")
  private func home(_ key: UInt64) -> Int {
    var mixed = key &* 0x9E37_79B9_7F4A_7C15
    mixed ^= mixed >> 29
    return Int(truncatingIfNeeded: mixed) & mask
  }

  /// The record of `key`, or nil. Under the gate.
  // Invariant: Indexes are masked into the pinned storage.
  @_semantics("tarwin.context.any")
  private func find(_ key: UInt64) -> Int? {
    var at = home(key)
    while true {
      let held = unsafe records[at].process
      if held == key { return at }
      if held == 0 { return nil }
      at = (at + 1) & mask
    }
  }

  /// The record of `key`, made when there is none; nil when only the
  /// mandatory empty slot remains. Under the gate.
  // Invariant: Indexes are masked into the pinned storage.
  @_semantics("tarwin.context.any")
  private func claim(_ key: UInt64) -> (index: Int, created: Bool)? {
    var at = home(key)
    while true {
      let held = unsafe records[at].process
      if held == key { return (at, false) }
      if held == 0 {
        guard used.load(ordering: .relaxed) < mask else { return nil }
        unsafe records[at].process = key
        used.add(1, ordering: .releasing)
        return (at, true)
      }
      at = (at + 1) & mask
    }
  }

  /// Whether every owner term in the record is zero. Under the gate.
  @_semantics("tarwin.context.any")
  private func empty(_ at: Int) -> Bool {
    var owner = 0
    while owner < Self.ownerSlots {
      if unsafe records[at].terms[owner] != 0 { return false }
      owner += 1
    }
    return true
  }

  /// Free the record at `at` and close the gap its probe run would have.
  /// Under the gate.
  // Invariant: Indexes are masked into the pinned storage.
  @_semantics("tarwin.context.any")
  private func vacate(_ at: Int) {
    var hole = at
    var next = (at + 1) & mask
    while true {
      let held = unsafe records[next].process
      if held == 0 { break }
      // A record may move to the hole when its home is not after the hole
      // on the way to where it is.
      let distance = (next - home(held)) & mask
      if distance >= (next - hole) & mask {
        unsafe records[hole] = records[next]
        hole = next
      }
      next = (next + 1) & mask
    }
    unsafe records[hole] = GpuExternalFootprintRecord()
    used.subtract(1, ordering: .releasing)
  }

  /// The saturated sum of one record's owner terms. Under the gate.
  @_semantics("tarwin.context.any")
  private func sum(_ at: Int) -> UInt64 {
    var total: UInt64 = 0
    var owner = 0
    while owner < Self.ownerSlots {
      let (added, overflow) = total.addingReportingOverflow(unsafe records[at].terms[owner])
      total = overflow ? UInt64.max : added
      owner += 1
    }
    return total
  }

  /// Publish the complete term `bytes` of external owner `owner` for
  /// `process`. The sink is offered the complete saturated external sum and
  /// only its `.charged` answer commits the owner term. `owner` is trusted
  /// composition data; an out-of-range owner is refused without touching a
  /// record. `overLimit` also covers a full fixed table, just as the GPU
  /// owner already reports fixed-storage exhaustion through that outcome.
  // Invariant: `process` is pinned task-space storage referenced by the
  // caller for the whole operation. The sink observes the aggregate under
  // the gate and does not reenter the table.
  @_semantics("tarwin.context.any")
  public func publish<S: GpuExternalFootprintSink>(
    owner: UInt8, of process: UnsafeMutablePointer<ProcessCallState>, to bytes: UInt64, sink: S
  ) -> DeviceMemoryCharge {
    guard Int(owner) < Self.ownerSlots else { return .overLimit }
    let key = unsafe process.pointee.koid
    gate.lock()
    defer { gate.unlock() }
    let found: (index: Int, created: Bool)
    if bytes == 0 {
      // Zero is the committed state of a process with no record. Do not
      // consume fixed storage merely to discover that there was nothing to
      // publish, especially when the table is otherwise full.
      guard let at = find(key) else { return .charged }
      found = (index: at, created: false)
    } else {
      guard let claimed = claim(key) else { return .overLimit }
      found = claimed
    }
    let at = found.index
    let ownerIndex = Int(owner)
    let held = unsafe records[at].terms[ownerIndex]
    let oldAggregate = sum(at)
    if held == bytes {
      // A zero publication of a process with no external term must not turn
      // the mandatory probe hole into a permanently occupied empty record.
      if found.created { vacate(at) }
      return .charged
    }
    unsafe records[at].terms[ownerIndex] = bytes
    let aggregate = sum(at)
    // Restore the exact old term before the sink is asked. The speculative
    // value is visible only inside this critical section and is needed only
    // to compute the candidate aggregate without a second probe.
    unsafe records[at].terms[ownerIndex] = held
    switch unsafe sink.publishExternalFootprint(
      of: process, replacing: oldAggregate, to: aggregate)
    {
    case .charged:
      unsafe records[at].terms[ownerIndex] = bytes
      if empty(at) { vacate(at) }
      return .charged
    case .overLimit:
      if found.created { vacate(at) }
      return .overLimit
    case .clientExiting:
      // The process no longer has a footprint owner to which any external
      // term can belong. Teardown publications after this edge are no-ops,
      // and retaining stale terms could only contaminate a retry.
      vacate(at)
      return .clientExiting
    }
  }

  /// One owner's committed term of `client`, zero when none exists.
  // Invariant: `client` is only read for its never-reused koid.
  @_semantics("tarwin.context.any")
  public func term(owner: UInt8, of client: UnsafePointer<ObjectHeader>) -> UInt64 {
    guard Int(owner) < Self.ownerSlots else { return 0 }
    let key = unsafe client.pointee.koid
    gate.lock()
    defer { gate.unlock() }
    guard let at = find(key) else { return 0 }
    return unsafe records[at].terms[Int(owner)]
  }

  /// The committed saturated external-footprint sum of `client`.
  // Invariant: As in `term`.
  @_semantics("tarwin.context.any")
  public func externalBytes(of client: UnsafePointer<ObjectHeader>) -> UInt64 {
    let key = unsafe client.pointee.koid
    gate.lock()
    defer { gate.unlock() }
    guard let at = find(key) else { return 0 }
    return sum(at)
  }

  /// `client` has terminated: its job no longer counts its footprint and
  /// late release edges of external owners publish nothing. Removal is keyed
  /// by the never-reused koid, so recycling the pinned process slot cannot
  /// drop another process's terms.
  // Invariant: `client` is only read for its never-reused koid.
  @_semantics("tarwin.context.any")
  public func terminated(_ client: UnsafePointer<ObjectHeader>) {
    let key = unsafe client.pointee.koid
    gate.lock()
    if let at = find(key) { vacate(at) }
    gate.unlock()
  }
}

/// The `GpuFootprintPublisher` adapter of a pinned external-footprint table.
///
/// The adapter is copyable because it owns neither the table nor the sink:
/// both are composition values over pinned kernel storage. GPU memory uses
/// owner slot zero. Other external owners publish through the same table
/// directly (or through a copy of this value's ``publishExternal(owner:of:to:)``
/// helper) so every external update is serialized into one lifecycle term.
@safe
public struct GpuExternalFootprintPublisher<S: GpuExternalFootprintSink>: GpuFootprintPublisher {
  public let footprints: UnsafePointer<KernelGpuExternalFootprints>
  public let sink: S

  /// `footprints` is pinned kernel storage that outlives every use of the
  /// adapter; `sink` is the composition's atomic lifecycle edge.
  // Invariant: The pinned-table promise is the caller's, taken once.
  @_semantics("tarwin.context.any")
  public init(footprints: UnsafePointer<KernelGpuExternalFootprints>, sink: S) {
    unsafe self.footprints = footprints
    self.sink = sink
  }

  /// Publish the complete GPU term as owner zero of the external sum.
  // Invariant: `process` is the live pinned process supplied by
  // `KernelGpuFootprints`.
  @_semantics("tarwin.context.any")
  public func publishGpuFootprint(
    of process: UnsafeMutablePointer<ProcessCallState>, to bytes: UInt64
  ) -> DeviceMemoryCharge {
    unsafe footprints.pointee.publish(
      owner: KernelGpuExternalFootprints.gpuOwner, of: process, to: bytes, sink: sink)
  }

  /// Drop the whole external-owner record of a terminated process. The
  /// process's lifecycle member no longer counts its footprint, so the terms
  /// cannot become allocation evidence for another owner or a recycled
  /// process slot.
  // Invariant: `client` is the process object header supplied by the
  // composition's termination edge.
  @_semantics("tarwin.context.any")
  public func gpuFootprintPublicationTerminated(_ client: UnsafePointer<ObjectHeader>) {
    unsafe footprints.pointee.terminated(client)
  }

  /// Publish another composition-assigned external owner through the same
  /// serialization edge. Owner zero remains the GPU term; callers that use
  /// it are deliberately publishing GPU bytes, not a separate owner.
  // Invariant: As in `publishGpuFootprint`.
  @_semantics("tarwin.context.any")
  public func publishExternal(
    owner: UInt8, of process: UnsafeMutablePointer<ProcessCallState>, to bytes: UInt64
  ) -> DeviceMemoryCharge {
    unsafe footprints.pointee.publish(owner: owner, of: process, to: bytes, sink: sink)
  }
}
