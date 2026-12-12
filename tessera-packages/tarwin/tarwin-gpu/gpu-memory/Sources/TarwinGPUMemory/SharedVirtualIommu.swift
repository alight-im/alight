import TarwinDevice
import TarwinDeviceKernel

/// The memory manager and architecture port as a backend-neutral
/// shared-virtual IOMMU adapter sees them (Tarwin §13.12).
///
/// `pin` pins the process's CPU page tables and answers them in the exact
/// type the translation backend installs. The pin belongs to the binding
/// until the matching `release`. Release is polled because the memory
/// composition can honestly be unable to finish it in the current device
/// lock or fault-service state: `.uncertain` and `.fault` keep the PASID,
/// the retained architectural invalidation key and the page-table pin
/// quarantined for exactly the same retirement step to be retried. The unit
/// half of context release is not repeated across such a retry.
public protocol GpuSharedProcessTableProvider: ~Copyable {
  /// The backend-specific description of pinned process page tables.
  associatedtype Tables

  /// Pin the page tables named by `process` — the memory manager's exact
  /// address-space identity, not a process object koid — and answer their
  /// backend description. Nil pins nothing.
  mutating func pinSharedProcessTables(of process: UInt64) -> Tables?

  /// Release the exact pin made by a successful `pinSharedProcessTables`.
  /// Completion means the hardware can no longer walk the tables: context
  /// detach, unit and device-cache invalidation and the device write drain
  /// have already completed. An uncertain answer leaves the pin owned by
  /// this binding and is retried; a completed release is never repeated.
  ///
  /// When an attach is refused before the tables were installed in hardware,
  /// releasing their fresh pin has no hardware lifetime to wait out and must
  /// complete in the same serialized operation. `.uncertain` is meaningful
  /// only for the pinned tables of a context that hardware has installed.
  mutating func releaseSharedProcessTables(of process: UInt64, tables: Tables) -> SvaCompletion
}

/// One process-table pin slot, indexed directly by PASID minus one. The
/// storage is caller-pinned because shared-virtual retirement can be
/// retried across arbitrary composition contexts but can never allocate.
public struct GpuSharedProcessSlot<Tables> {
  fileprivate var process: UInt64 = 0
  fileprivate var tables: Tables? = nil
  // The adapter's exact-once evidence for the unit half of release. The
  // memory half can be uncertain and retried after the hardware half has
  // completed; repeating hardware release would be false evidence on
  // backends whose vacancy transition is not idempotent.
  fileprivate var unitReleased = false
  public init() {}
}

/// A VT-d architecture-port table provider as the backend-neutral adapter's
/// completion-aware provider. The legacy port operation is synchronous and
/// infallible once called, so completion is exact rather than a convenience
/// success: the backend-neutral adapter still runs it only after every
/// hardware lifetime of the tables has ended. The referenced provider is a
/// pinned composition object that outlives this veneer.
@safe
public struct GpuVtdProcessTablePinning<P: GpuVtdProcessTableProvider & ~Copyable>:
  GpuSharedProcessTableProvider, ~Copyable
{
  public typealias Tables = VtdProcessTables
  private let provider: UnsafeMutablePointer<P>

  // Invariant: `provider` is caller-pinned for this value's life and is
  // serialized with the adapter that uses it.
  @_semantics("tarwin.context.any")
  public init(provider: UnsafeMutablePointer<P>) {
    unsafe self.provider = provider
  }

  @_semantics("tarwin.context.any")
  public mutating func pinSharedProcessTables(of process: UInt64) -> VtdProcessTables? {
    unsafe provider.pointee.pinVtdProcessTables(of: process)
  }

  @_semantics("tarwin.context.any")
  public mutating func releaseSharedProcessTables(
    of process: UInt64, tables: VtdProcessTables
  ) -> SvaCompletion {
    unsafe provider.pointee.releaseVtdProcessTables(of: process, tables: tables)
    return .complete
  }
}

/// An SMMUv3 architecture-port provider as the backend-neutral adapter's
/// completion-aware provider, with the same pinning and completion contract
/// as `GpuVtdProcessTablePinning`.
@safe
public struct GpuSmmuv3ProcessTablePinning<P: GpuSmmuv3ProcessTableProvider & ~Copyable>:
  GpuSharedProcessTableProvider, ~Copyable
{
  public typealias Tables = Smmuv3ProcessTables
  private let provider: UnsafeMutablePointer<P>

  // Invariant: as for `GpuVtdProcessTablePinning.init`.
  @_semantics("tarwin.context.any")
  public init(provider: UnsafeMutablePointer<P>) {
    unsafe self.provider = provider
  }

  @_semantics("tarwin.context.any")
  public mutating func pinSharedProcessTables(of process: UInt64) -> Smmuv3ProcessTables? {
    unsafe provider.pointee.pinSmmuv3ProcessTables(of: process)
  }

  @_semantics("tarwin.context.any")
  public mutating func releaseSharedProcessTables(
    of process: UInt64, tables: Smmuv3ProcessTables
  ) -> SvaCompletion {
    unsafe provider.pointee.releaseSmmuv3ProcessTables(of: process, tables: tables)
    return .complete
  }
}

/// A RISC-V IOMMU architecture-port provider as the backend-neutral
/// adapter's completion-aware provider, with the same pinning and
/// completion contract as `GpuVtdProcessTablePinning`.
@safe
public struct GpuRiscvIommuProcessTablePinning<P: GpuRiscvIommuProcessTableProvider & ~Copyable>:
  GpuSharedProcessTableProvider, ~Copyable
{
  public typealias Tables = RiscvIommuProcessTables
  private let provider: UnsafeMutablePointer<P>

  // Invariant: as for `GpuVtdProcessTablePinning.init`.
  @_semantics("tarwin.context.any")
  public init(provider: UnsafeMutablePointer<P>) {
    unsafe self.provider = provider
  }

  @_semantics("tarwin.context.any")
  public mutating func pinSharedProcessTables(of process: UInt64) -> RiscvIommuProcessTables? {
    unsafe provider.pointee.pinRiscvIommuProcessTables(of: process)
  }

  @_semantics("tarwin.context.any")
  public mutating func releaseSharedProcessTables(
    of process: UInt64, tables: RiscvIommuProcessTables
  ) -> SvaCompletion {
    unsafe provider.pointee.releaseRiscvIommuProcessTables(of: process, tables: tables)
    return .complete
  }
}

/// An AMD-Vi architecture-port provider as the backend-neutral adapter's
/// completion-aware provider, with the same pinning and completion contract
/// as `GpuVtdProcessTablePinning`. The table value retains the architecture
/// port's privileged-request proof; this veneer changes only the release
/// completion shape.
@safe
public struct GpuAmdViProcessTablePinning<P: GpuAmdViProcessTableProvider & ~Copyable>:
  GpuSharedProcessTableProvider, ~Copyable
{
  public typealias Tables = AmdViProcessTables
  private let provider: UnsafeMutablePointer<P>

  // Invariant: as for `GpuVtdProcessTablePinning.init`.
  @_semantics("tarwin.context.any")
  public init(provider: UnsafeMutablePointer<P>) {
    unsafe self.provider = provider
  }

  @_semantics("tarwin.context.any")
  public mutating func pinSharedProcessTables(of process: UInt64) -> AmdViProcessTables? {
    unsafe provider.pointee.pinAmdViProcessTables(of: process)
  }

  @_semantics("tarwin.context.any")
  public mutating func releaseSharedProcessTables(
    of process: UInt64, tables: AmdViProcessTables
  ) -> SvaCompletion {
    unsafe provider.pointee.releaseAmdViProcessTables(of: process, tables: tables)
    return .complete
  }
}

/// A backend-neutral ``GpuSharedVirtualHardware`` implementation over the
/// device kernel's `IommuDma` shared-virtual operations (Tarwin §13.12,
/// §19.4 rule 5).
///
/// The adapter joins four pieces the architecture composition already owns:
/// the live translation unit and group domain inside `dma`, the fixed
/// architectural-key retention of `keys`, the memory/architecture table
/// provider, and the device lane that stops page requests and drains writes.
/// It deliberately does not reimplement backend invalidation fanout: VT-d,
/// SMMUv3, RISC-V IOMMU and AMD-Vi differ in whether whole-context
/// invalidation is domain- or requester-scoped, and `IommuDma` is the one
/// owner of that rule.
///
/// `lease` is the exact slot lease whose domain the IOMMU composition
/// attached. Retention of the installation key is proved before hardware is
/// touched. Retirement performs the unit-side context release at most once
/// even when the memory pin's release is uncertain and the final step is
/// retried. Range invalidation carries the retained key and completes the
/// IOMMU invalidation before every offered device-cache invalidation, as
/// memory revocation requires.
///
/// The referenced `dma`, provider, lane, key storage and slot storage are
/// pinned composition objects that outlive the adapter. All operations run
/// under the device serialization of the domain and translation unit; after
/// initialization nothing allocates or scans PASIDs.
@safe
public struct GpuIommuSharedVirtualHardware<
  T: SvaTranslation,
  Pins: DmaMemoryPins,
  Tables: GpuSharedProcessTableProvider & ~Copyable,
  Lane: GpuSharedVirtualDeviceLane & ~Copyable
>: GpuSharedVirtualHardware, ~Copyable where Tables.Tables == T.ProcessTables {
  /// The exact device-slot lease whose group domain receives the process
  /// contexts. Lease epoch equality is enforced inside every `IommuDma`
  /// operation, so a stale adapter cannot program a replacement lease's
  /// domain even when its group number is unchanged.
  public let lease: GroupLease
  private let dma: UnsafeMutablePointer<IommuDma<T, Pins>>
  private let keys: IommuSvaKeys
  private let tables: UnsafeMutablePointer<Tables>
  private let lane: UnsafeMutablePointer<Lane>
  private let slots: UnsafeMutableBufferPointer<GpuSharedProcessSlot<T.ProcessTables>>
  private let pasidCapacity: Int

  /// `slots` has one pristine slot for every PASID the domain may use,
  /// indexed by PASID minus one, and `keys` was constructed for the same
  /// capacity. `keys` is the retained-key storage of this one lease's
  /// domain, never shared with another group or lease; the adapter adopts
  /// but does not own it.
  // Invariant: every pointer and buffer is the caller's pinned storage for
  // the adapter's life. The unit, domains, key storage and slots mutate
  // only under the device serialization whose caller uses this adapter.
  @_semantics("tarwin.context.any")
  public init?(
    lease: GroupLease,
    dma: UnsafeMutablePointer<IommuDma<T, Pins>>,
    keys: IommuSvaKeys,
    tables: UnsafeMutablePointer<Tables>,
    lane: UnsafeMutablePointer<Lane>,
    slots storage: UnsafeMutableBufferPointer<GpuSharedProcessSlot<T.ProcessTables>>
  ) {
    guard lease.node != 0, lease.group != 0, lease.process != 0, lease.epoch != 0,
      !storage.isEmpty, storage.count <= SvaDomain.maximumCapacity,
      keys.capacity == storage.count
    else { return nil }
    self.lease = lease
    unsafe self.dma = dma
    self.keys = keys
    unsafe self.tables = tables
    unsafe self.lane = lane
    unsafe slots = storage
    pasidCapacity = storage.count
    for at in storage.indices { unsafe storage[at] = GpuSharedProcessSlot() }
  }

  @inline(__always)
  private func slotIndex(group: UInt64, pasid: UInt32) -> Int? {
    guard group == lease.group, pasid != 0, pasid <= UInt32(pasidCapacity) else { return nil }
    return Int(pasid) - 1
  }

  /// Pin `process`'s page tables and install exactly `pasid` for them in
  /// the live lease's domain. Key retention is proved before the pin and
  /// hardware install, so a context cannot be installed without the exact
  /// architectural invalidation key its detached retirement must carry.
  /// Failure publishes neither the slot nor a retained pin.
  // Invariant: key storage is serialized with the hardware install by the
  // device lock. Because the public key probe found the slot vacant in
  // that serialization, the matching `store` after a successful install
  // cannot race another user of the same PASID slot.
  @_semantics("tarwin.context.any")
  public mutating func attach(group: UInt64, pasid: UInt32, process: UInt64) -> Bool {
    guard let at = slotIndex(group: group, pasid: pasid), process != 0,
      unsafe slots[at].process == 0,
      keys.key(forPasid: pasid) == nil,
      let processTables = unsafe tables.pointee.pinSharedProcessTables(of: process)
    else { return false }
    guard
      let key = unsafe dma.pointee.installSharedContext(
        lease: lease, pasid: pasid, tables: processTables)
    else {
      // The context was never installed, so the fresh pin has no hardware
      // lifetime. The provider contract makes this release synchronous;
      // only an installed context's later retirement may legitimately
      // answer uncertainty.
      _ = unsafe tables.pointee.releaseSharedProcessTables(
        of: process, tables: processTables)
      return false
    }
    // The preflight and this store are one serialized key-storage
    // operation sequence, so a store failure here is damage outside the
    // storage contract. Do not release the pin underneath an installed
    // hardware context, and do not report a binding.
    guard keys.store(pasid: pasid, key: key) else { return false }
    unsafe slots[at].process = process
    unsafe slots[at].tables = processTables
    return true
  }

  /// Run one mandatory retirement step for a live binding. IOMMU command
  /// failure is uncertainty and leaves the exact step retryable. Missing
  /// adapter pin state is a fault because the PASID can no longer be proved
  /// quarantined; a missing architectural key is fail-closed uncertainty,
  /// never a guessed invalidation.
  // Invariant: as for `attach`; in particular `slots` indexes only inside
  // its pinned capacity after `slotIndex`.
  @_semantics("tarwin.context.any")
  public mutating func retire(_ step: SvaStep, group: UInt64, pasid: UInt32) -> SvaCompletion {
    guard let at = slotIndex(group: group, pasid: pasid),
      unsafe slots[at].process != 0, unsafe slots[at].tables != nil
    else { return .fault }
    switch step {
    case .stoppingRequests:
      return unsafe lane.pointee.stopSharedVirtualPageRequests(group: group, pasid: pasid)
    case .detaching:
      return unsafe dma.pointee.detachSharedContext(lease: lease, pasid: pasid)
        ? .complete : .uncertain
    case .invalidatingIotlb:
      guard let key = keys.key(forPasid: pasid) else { return .uncertain }
      return unsafe dma.pointee.invalidateSharedContext(
        lease: lease, pasid: pasid, key: key)
        ? .complete : .uncertain
    case .invalidatingAtc:
      return unsafe dma.pointee.invalidateSharedContextDeviceCaches(lease: lease, pasid: pasid)
        ? .complete : .uncertain
    case .drainingWrites:
      return unsafe lane.pointee.drainSharedVirtualWrites(group: group, pasid: pasid)
    case .releasingPageTables:
      // Unit-side release is evidence, not an idempotent write on every
      // backend. Complete it once and retain that fact across retries of
      // the memory-pin release; only after both halves complete may the
      // PASID slot and architectural key be vacant.
      if !(unsafe slots[at].unitReleased) {
        guard unsafe dma.pointee.releaseSharedContext(lease: lease, pasid: pasid)
        else { return .uncertain }
        unsafe slots[at].unitReleased = true
      }
      let process = unsafe slots[at].process
      guard let processTables = unsafe slots[at].tables else { return .fault }
      let released = unsafe tables.pointee.releaseSharedProcessTables(
        of: process, tables: processTables)
      guard released == .complete else { return released }
      unsafe slots[at] = GpuSharedProcessSlot()
      keys.clear(pasid: pasid)
      return .complete
    }
  }

  /// Invalidate every cached translation of a 4 KiB-granule live-memory
  /// range. The operation names the retained architectural key exactly;
  /// `IommuDma` completes the unit invalidation of each granule before the
  /// matching invalidation of every offered device cache. False leaves the
  /// memory range quarantined for the memory owner's retry.
  // Invariant: as for `attach`.
  @_semantics("tarwin.context.any")
  public mutating func invalidateRange(group: UInt64, pasid: UInt32, base: UInt64, size: UInt64)
    -> Bool
  {
    guard let at = slotIndex(group: group, pasid: pasid),
      sharedVirtualRangeEnd(base: base, size: size) != nil,
      unsafe slots[at].process != 0,
      let key = keys.key(forPasid: pasid)
    else { return false }
    return unsafe dma.pointee.invalidateSharedPages(
      lease: lease, pasid: pasid, key: key, base: base, bytes: size)
  }
}
