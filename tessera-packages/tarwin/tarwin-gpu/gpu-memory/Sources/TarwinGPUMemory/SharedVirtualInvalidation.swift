import Synchronization

/// The machine-specific invalidation operation of one pinned adapter. The
/// composition supplies it beside the adapter context; it captures nothing.
/// A generic registry cannot form this callback itself: references to the
/// adapter's generic parameter would become closure captures, and kernel
/// registration is not allowed to allocate closure state. In the concrete
/// composition the same noncapturing closure is only a function pointer.
public typealias GpuSharedVirtualInvalidate = @convention(c) (
  UnsafeMutableRawPointer, UInt64, UInt32, UInt64, UInt64
) -> Bool

/// One registered shared-virtual hardware adapter. The composition pins a
/// fixed buffer of these records; the adapter the record names is pinned for
/// the kernel's life once publication completes.
///
/// Registration is a release publication through `state`: a memory revocation
/// running on another processor either sees no entry or sees the complete
/// adapter pointer and invocation stamp. Entries are never removed. A device
/// group is therefore registered before the first PASID of that group can be
/// bound, and its adapter storage remains valid even after orderly removal of
/// the device; range revocations do not take the device lock and cannot wait
/// for a teardown-time unregister.
@safe
public struct GpuSharedVirtualInvalidationEntry: ~Copyable {
  fileprivate static let empty: UInt8 = 0
  fileprivate static let publishing: UInt8 = 1
  fileprivate static let live: UInt8 = 2

  fileprivate let state = Atomic<UInt8>(0)
  fileprivate var group: UInt64 = 0
  fileprivate var context: UnsafeMutableRawPointer? = nil
  fileprivate var invalidate: GpuSharedVirtualInvalidate? = nil

  @_semantics("tarwin.context.any")
  public init() {}

  /// Publish `context` and `invalidate` as the adapter of `group` in an
  /// empty entry. The callback captures nothing, so storing it does not
  /// allocate closure state.
  // Invariant: the context is pinned for the kernel composition's life
  // after publication, and the callback was supplied with it for exactly
  // the adapter object it names.
  @_semantics("tarwin.context.any")
  fileprivate mutating func publish(
    group: UInt64, context: UnsafeMutableRawPointer, invalidate callback: GpuSharedVirtualInvalidate
  ) {
    self.group = group
    unsafe self.context = context
    unsafe invalidate = callback
    state.store(Self.live, ordering: .releasing)
  }

  /// Invoke the live adapter. Missing publication state is a refusal, never a
  /// partial success: the memory owner keeps the backing quarantined and can
  /// retry after the composition finishes registration.
  // Invariant: as for `publish`.
  @_semantics("tarwin.context.any")
  fileprivate func invoke(group: UInt64, pasid: UInt32, base: UInt64, size: UInt64) -> Bool {
    guard state.load(ordering: .acquiring) == Self.live, self.group == group else { return false }
    guard let context = unsafe self.context, let invalidate = unsafe self.invalidate else {
      return false
    }
    return unsafe invalidate(context, group, pasid, base, size)
  }
}

/// The fixed dispatch table beneath the memory machine's
/// `invalidateDeviceTranslations` hook (Tarwin.md section 13.12).
///
/// The memory manager enumerates the process's active `(device, PASID)`
/// bindings. This table turns each device identity — the IOMMU group recorded
/// in the binding — into the one pinned adapter for that group, without
/// knowing the adapter's concrete IOMMU-model generic parameters. Neither
/// registration nor lookup allocates; lookup is an open-addressed probe in
/// fixed storage, never a scan of processes, PASIDs or unrelated device
/// state.
///
/// Entries are publish-once. Registration operations are serialized with one
/// another by the device-composition caller, but one registration may run
/// while memory revocations use older entries: publication is atomic at the
/// entry, and a group cannot have a binding whose invalidation could be
/// requested before registration has completed. Removal and replacement are
/// deliberately absent. The adapter storage is pinned kernel composition
/// memory and remains able to answer after device removal; orderly
/// shared-virtual retirement removes the bindings first, so a live range
/// revocation never names a removed device.
@safe
public struct GpuSharedVirtualInvalidation: @unchecked Sendable {
  private let entries: UnsafeMutableBufferPointer<GpuSharedVirtualInvalidationEntry>

  /// Construct the table over uninitialized `entries`, initializing every
  /// record here. The buffer must remain pinned while any copy of this value
  /// can be reached. An empty table is valid for a machine without
  /// shared-virtual devices; registration and invalidation both refuse it.
  // Invariant: no entry is read before this initialization publishes it;
  // afterwards every access is inside `entries.count` by construction.
  @_semantics("tarwin.context.any")
  public init(entries storage: UnsafeMutableBufferPointer<GpuSharedVirtualInvalidationEntry>) {
    if let base = storage.baseAddress {
      for at in storage.indices {
        unsafe (base + at).initialize(to: GpuSharedVirtualInvalidationEntry())
      }
    }
    unsafe entries = storage
  }

  /// Adopt storage already initialized by `init(entries:)` or by a live copy
  /// of this table. The value is only a veneer over caller-pinned storage.
  // Invariant: as for `init(entries:)`, with the storage already carrying
  // table records.
  @_semantics("tarwin.context.any")
  public init(continuing storage: UnsafeMutableBufferPointer<GpuSharedVirtualInvalidationEntry>) {
    unsafe entries = storage
  }

  /// Avalanche-mix the kernel-controlled group before choosing a probe
  /// position so large aligned identifiers do not collect in one chain. The
  /// constants are the SplitMix finalizer's odd multipliers; their exact
  /// values are part of the mixing function, not policy.
  @inline(__always)
  private static func probeStart(group: UInt64, capacity: Int) -> Int {
    var mixed = group
    mixed ^= mixed >> 30
    mixed = mixed &* 0xbf58_476d_1ce4_e5b9
    mixed ^= mixed >> 27
    mixed = mixed &* 0x94d0_49bb_1331_11eb
    mixed ^= mixed >> 31
    return Int(mixed % UInt64(capacity))
  }

  /// Register `context` and `invalidate` as the invalidation adapter of
  /// `group`. False means the group is invalid or already registered, or
  /// the fixed table is full; nothing is published then. Registration does
  /// not allocate, sleep or touch the memory manager. The caller registers
  /// a group before any shared-virtual binding of it is published and keeps
  /// the adapter pinned permanently, as the entry documentation requires.
  /// The device composition serializes registrations with one another;
  /// invalidations are the concurrent readers the entry publication
  /// protocol handles.
  // Invariant: the callback and context were supplied together for exactly
  // the pinned adapter object. The atomic state transition is this
  // function's only cross-processor publication. Until it succeeds the
  // plain fields are private to this registration; after it they are
  // immutable.
  @_semantics("tarwin.context.any")
  public func register(
    group: UInt64, context: UnsafeMutableRawPointer,
    invalidate callback: GpuSharedVirtualInvalidate
  ) -> Bool {
    let capacity = unsafe entries.count
    guard group != 0, capacity != 0 else { return false }
    var at = Self.probeStart(group: group, capacity: capacity)
    var probes = 0
    while probes < capacity {
      let state = unsafe entries[at].state.load(ordering: .acquiring)
      if state == GpuSharedVirtualInvalidationEntry.empty {
        let (exchanged, _) = unsafe entries[at].state.compareExchange(
          expected: GpuSharedVirtualInvalidationEntry.empty,
          desired: GpuSharedVirtualInvalidationEntry.publishing,
          ordering: .acquiringAndReleasing)
        if exchanged {
          unsafe entries[at].publish(group: group, context: context, invalidate: callback)
          return true
        }
        at = at + 1 == capacity ? 0 : at + 1
        probes += 1
      } else {
        if state == GpuSharedVirtualInvalidationEntry.live,
          unsafe entries[at].group == group
        { return false }
        at = at + 1 == capacity ? 0 : at + 1
        probes += 1
      }
    }
    return false
  }

  /// Invalidate `[base, base + size)` in the adapter registered for `device`
  /// and `pasid`. This is exactly the machine hook shape memory revocation
  /// uses. False means the group was never registered, registration is still
  /// being published, the binding or range shape is invalid, or the adapter
  /// could not complete the shootdown; in every case the caller treats the
  /// memory revocation as uncompleted and retries or quarantines according
  /// to its own operation. Successful invalidations already performed for a
  /// prefix inside the adapter remain successful because the operation is
  /// idempotent.
  // Invariant: the adapter pointer is the pinned pointer published in its
  // entry; this veneer neither retains nor releases the object.
  @_semantics("tarwin.context.any")
  public func invalidate(device: UInt64, pasid: UInt32, base: UInt64, size: UInt64) -> Bool {
    let capacity = unsafe entries.count
    guard device != 0, pasid != 0, capacity != 0,
      sharedVirtualRangeEnd(base: base, size: size) != nil
    else { return false }
    var at = Self.probeStart(group: device, capacity: capacity)
    var probes = 0
    while probes < capacity {
      let state = unsafe entries[at].state.load(ordering: .acquiring)
      if state == GpuSharedVirtualInvalidationEntry.empty { return false }
      if state == GpuSharedVirtualInvalidationEntry.live,
        unsafe entries[at].group == device
      {
        return unsafe entries[at].invoke(group: device, pasid: pasid, base: base, size: size)
      }
      at = at + 1 == capacity ? 0 : at + 1
      probes += 1
    }
    return false
  }
}

/// The production machine-composition boundary for the memory owner's
/// shared-virtual device shootdown hook (Tarwin.md section 13.12).
///
/// A composing kernel machine supplies the pinned invalidation table it
/// already populates with its IOMMU adapters. It can then conform to the
/// memory kernel's machine surface without restating the dispatch, failure
/// or pinning rules beside every memory composition. The witness has the
/// exact name and argument shape of the memory hook although this package
/// remains below the memory kernel package and does not import it.
public protocol GpuSharedVirtualServiceMachine {
  /// The kernel composition's fixed adapter table. The table value is a
  /// copyable veneer over pinned storage, exactly as its initializer defines.
  var gpuSharedVirtualInvalidation: GpuSharedVirtualInvalidation { get }
}

extension GpuSharedVirtualServiceMachine {
  /// Invalidate device translations of one process range through the
  /// composition's one registered-adapter table. This hook runs under the
  /// memory lock: it performs bounded fixed-table dispatch and the adapter's
  /// non-sleeping IOMMU invalidation only, never driver-lock acquisition or
  /// allocation.
  @_semantics("tarwin.context.any")
  public func invalidateDeviceTranslations(
    device: UInt64, pasid: UInt32, base: UInt64, size: UInt64
  ) -> Bool {
    gpuSharedVirtualInvalidation.invalidate(device: device, pasid: pasid, base: base, size: size)
  }
}
