import Synchronization
import TarwinCallKernel
import TarwinObject
import TarwinSync

/// The ledger's record of one process: the GPU memory charged to it.
@safe
public struct GpuFootprintRecord {
  // All under the gate. The address of the process's header; zero when the
  // record is free.
  fileprivate var process: UInt = 0
  fileprivate var gpu: UInt64 = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The composition edge that publishes the GPU term of a process's
/// footprint.
///
/// Tarwin's lifecycle registry is the one writer of the process footprint
/// (Tarwin §13.13, decision TA-015): it composes the memory package's term,
/// the immutable per-process backing it charged at admission and every
/// external term, then publishes that composition to pressure accounting
/// and the job tree. This protocol is the narrow edge the GPU ledger needs
/// of that composition. `bytes` is the process's complete GPU term, never a
/// delta and never the whole external-footprint total when another external
/// owner exists; the implementation owns the aggregation and serialization
/// of those external terms.
///
/// The ledger calls it under its gate. The implementation must not sleep or
/// reenter the ledger, and must make refusal atomic: `.charged` means the
/// exact GPU term was published, while `.overLimit` and `.clientExiting`
/// mean the previously published term is still intact. A synchronous
/// allocation can therefore fail at a job memory limit without a transient
/// over-limit footprint becoming allocation evidence. Lifecycle's external
/// footprint operation is level-state publication with deferred violation
/// enforcement, so an implementation used for synchronous allocation owns
/// the preflight, serialization or compensation needed to preserve this
/// refusal contract before resolving `process` and publishing the external
/// term there.
public protocol GpuFootprintPublisher {
  @_semantics("tarwin.context.any")
  func publishGpuFootprint(
    of process: UnsafeMutablePointer<ProcessCallState>, to bytes: UInt64
  ) -> DeviceMemoryCharge

  /// Drop publication-side state owned for `client` when its process
  /// terminates. The GPU ledger removes its own record separately; this edge
  /// exists for implementations whose aggregation spans owner terms beyond
  /// the GPU term. It runs without the ledger gate held, must not sleep and
  /// must not reenter the ledger.
  @_semantics("tarwin.context.any")
  func gpuFootprintPublicationTerminated(_ client: UnsafePointer<ObjectHeader>)
}

extension GpuFootprintPublisher {
  /// A publisher whose termination state is entirely lifecycle-owned needs
  /// no separate aggregation cleanup.
  @_semantics("tarwin.context.any")
  public func gpuFootprintPublicationTerminated(_ client: UnsafePointer<ObjectHeader>) {}
}

/// The GPU memory charged to every process (Tarwin §22.1 rule 2).
///
/// This is the fixed, allocation-free owner of the GPU term. It deliberately
/// does not add the memory package's bytes, fixed process backing or
/// lifecycle registration storage and does not write a total into the job
/// tree: lifecycle owns every footprint composition and publication edge
/// (§13.13, TA-015). Each charge or release computes the complete GPU term
/// here and publishes it through ``GpuFootprintPublisher`` while the term is
/// still uncommitted. Only after the publisher answers `.charged` does the
/// ledger commit the term, so a driver-visible description and the footprint
/// it is charged to cannot disagree.
///
/// A process's record is found by the address of its header in an
/// open-addressed table, so every operation costs the same however many
/// processes have GPU memory, plus the publisher's own bounded publication
/// cost. A record exists while the GPU term is not zero.
///
/// Locks, outermost first: the device space's lock (a charge runs under
/// it), the gate here, the publisher's external-footprint serialization and
/// the job-tree lock beneath it. Nothing here sleeps.
@safe
public struct KernelGpuFootprints: ~Copyable, @unchecked Sendable {
  public let tasks: UnsafeMutablePointer<KernelTaskSpace>
  private let records: UnsafeMutablePointer<GpuFootprintRecord>
  private let mask: Int
  private let gate = KernelSpinLock()
  // Under the gate.
  private let used = Atomic<Int>(0)

  /// `tasks` is the kernel's pinned task space. `records` is the caller's
  /// pinned storage, reached only through the ledger: a power-of-two count,
  /// at least twice the processes that can exist at once, so a probe is
  /// short and a record is always free.
  // Invariant: The caller's promise above, taken once. Every index used
  // below is masked into the count checked here.
  @_semantics("tarwin.context.any")
  public init?(
    tasks: UnsafeMutablePointer<KernelTaskSpace>,
    records storage: UnsafeMutableBufferPointer<GpuFootprintRecord>
  ) {
    guard let records = storage.baseAddress, storage.count >= 2,
      storage.count & (storage.count - 1) == 0
    else { return nil }
    unsafe self.tasks = tasks
    unsafe self.records = records
    mask = storage.count - 1
    unsafe storage.initialize(repeating: GpuFootprintRecord())
  }

  /// Processes with a record: a GPU term that is not zero.
  public var recordCount: Int {
    @_semantics("tarwin.context.any") get { used.load(ordering: .acquiring) }
  }

  @_semantics("tarwin.context.any")
  private func home(_ key: UInt) -> Int {
    // Headers are slab elements: the low bits carry nothing.
    var mixed = UInt64(key) &* 0x9E37_79B9_7F4A_7C15
    mixed ^= mixed >> 29
    return Int(truncatingIfNeeded: mixed) & mask
  }

  /// The record of `key`, or nil. Under the gate.
  // Invariant: Indexes are masked into the storage.
  @_semantics("tarwin.context.any")
  private func find(_ key: UInt) -> Int? {
    var at = home(key)
    while true {
      let held = unsafe records[at].process
      if held == key { return at }
      if held == 0 { return nil }
      at = (at + 1) & mask
    }
  }

  /// The record of `key`, made when there is none; nil when no record but
  /// the last free one is left, which stays free so that probes end. Under
  /// the gate.
  // Invariant: Indexes are masked into the storage.
  @_semantics("tarwin.context.any")
  private func claim(_ key: UInt) -> Int? {
    var at = home(key)
    while true {
      let held = unsafe records[at].process
      if held == key { return at }
      if held == 0 {
        guard used.load(ordering: .relaxed) < mask else { return nil }
        unsafe records[at].process = key
        used.add(1, ordering: .releasing)
        return at
      }
      at = (at + 1) & mask
    }
  }

  /// Free the record at `at` and close the gap its probe run would have:
  /// the records after it move back as far as their home allows. Under the
  /// gate.
  // Invariant: Indexes are masked into the storage.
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
    unsafe records[hole] = GpuFootprintRecord()
    used.subtract(1, ordering: .releasing)
  }

  /// Add `bytes` of GPU memory to the footprint term of `client` (Tarwin
  /// §22.1 rule 2), or refuse and change nothing:
  /// `DeviceMemoryCallMachine.chargeDeviceMemory`. `overLimit` when the
  /// publisher's footprint composition refuses the bytes or the ledger has
  /// no record left; `clientExiting` when the client is not a process of the
  /// task space, is to terminate or has left its job. The caller holds a
  /// reference to `client`.
  // Invariant: `tasks` is the pinned space the initializer was promised;
  // the client's state is kept by the caller's reference.
  @_semantics("tarwin.context.any")
  public func charge<P: GpuFootprintPublisher>(
    client: UnsafePointer<ObjectHeader>, bytes: UInt64, publisher: P
  ) -> DeviceMemoryCharge {
    guard let process = unsafe tasks.pointee.process(of: client),
      let standing = unsafe tasks.pointee.standing(of: process), standing.gate != .terminate
    else { return .clientExiting }
    if bytes == 0 { return .charged }
    gate.lock()
    defer { gate.unlock() }
    guard let at = claim(UInt(bitPattern: client)) else { return .overLimit }
    let held = unsafe records[at].gpu
    let (gpu, overflow) = held.addingReportingOverflow(bytes)
    guard !overflow else {
      if held == 0 { vacate(at) }
      return .overLimit
    }
    let answer = unsafe publisher.publishGpuFootprint(of: process, to: gpu)
    guard answer == .charged else {
      if held == 0 { vacate(at) }
      return answer
    }
    unsafe records[at].gpu = gpu
    return .charged
  }

  /// Take back what one `charge` of `client` added:
  /// `DeviceMemoryCallMachine.releaseDeviceMemory`. A process that has
  /// terminated has no record and its job no longer counts it (§11.5), so
  /// there is nothing to take back; bytes beyond what is charged are not
  /// taken. The caller holds a reference to `client`.
  // Invariant: As in `charge`.
  @_semantics("tarwin.context.any")
  public func release<P: GpuFootprintPublisher>(
    client: UnsafePointer<ObjectHeader>, bytes: UInt64, publisher: P
  ) {
    if bytes == 0 { return }
    guard let process = unsafe tasks.pointee.process(of: client) else { return }
    gate.lock()
    defer { gate.unlock() }
    guard let at = find(UInt(bitPattern: client)) else { return }
    let held = unsafe records[at].gpu
    let gpu = held >= bytes ? held - bytes : 0
    switch unsafe publisher.publishGpuFootprint(of: process, to: gpu) {
    case .charged:
      unsafe records[at].gpu = gpu
      if gpu == 0 { vacate(at) }
    case .clientExiting:
      // A process that left its job has no footprint owner left to publish
      // the smaller term to. Teardown removes the whole member charge, so
      // retaining this record would only preserve bytes nobody can use.
      vacate(at)
    case .overLimit:
      // Shrinking a term cannot honestly exceed a footprint limit. Keep the
      // old term if a composition violates that publisher contract.
      break
    }
  }

  /// The GPU memory charged to `client`.
  // Invariant: The record is read under the gate.
  @_semantics("tarwin.context.any")
  public func gpuBytes(of client: UnsafePointer<ObjectHeader>) -> UInt64 {
    gate.lock()
    defer { gate.unlock() }
    guard let at = find(UInt(bitPattern: client)) else { return 0 }
    return unsafe records[at].gpu
  }

  /// `client` has terminated (§11.5): its job no longer counts it, and its
  /// record goes. Device-local memory still described for it is released by
  /// `KernelDeviceMemorySpace.withdraw(client:)`, before or after this.
  // Invariant: The address is only compared.
  @_semantics("tarwin.context.any")
  public func terminated(_ client: UnsafePointer<ObjectHeader>) {
    gate.lock()
    if let at = find(UInt(bitPattern: client)) { vacate(at) }
    gate.unlock()
  }
}
