import Synchronization

/// The machine-specific joint publication operation of one pinned IOMMU
/// adapter. The composition supplies it beside the adapter context. It must
/// not capture mutable driver state: a production value is a function pointer
/// to the adapter's already-written publication method in a freestanding
/// kernel, never closure-boxed driver state.
///
/// The operation invokes the supplied shared-table closure exactly once
/// before committing the PRI response or ATS grant. It returns exact proof of
/// that operation, or nil before any table edit when the device operation
/// cannot be prepared.
public typealias GpuSharedVirtualPublish = (
  UnsafeMutableRawPointer, GpuSharedVirtualDevicePublication, () -> Bool
) -> GpuSharedVirtualDevicePublicationProof?

/// One registered shared-virtual publication adapter. The composition pins a
/// fixed buffer of these records; the adapter the record names is pinned for
/// the kernel's life once publication completes.
///
/// Registration is a release publication through `state`: a device fault
/// service running on another processor either sees no entry or sees the
/// complete adapter pointer and operation. Entries are never removed for the
/// same reason as invalidation entries: publication and teardown do not take
/// a common driver lock, and a device group must have been registered before
/// the first PASID of that group can be bound.
@safe
public struct GpuSharedVirtualPublicationEntry: ~Copyable {
  fileprivate static let empty: UInt8 = 0
  fileprivate static let publishing: UInt8 = 1
  fileprivate static let live: UInt8 = 2

  fileprivate let state = Atomic<UInt8>(0)
  fileprivate var group: UInt64 = 0
  fileprivate var context: UnsafeMutableRawPointer? = nil
  fileprivate var publish: GpuSharedVirtualPublish? = nil

  @_semantics("tarwin.context.any")
  public init() {}

  /// Publish `context` and `publish` as the adapter of `group` in an empty
  /// entry. The callback is supplied already formed; storing the function
  /// value here is not the operation that would box captures.
  // Invariant: the context is pinned for the kernel composition's life
  // after publication, and the callback was supplied with it for exactly
  // the adapter object it names.
  @_semantics("tarwin.context.any")
  fileprivate mutating func publish(
    group: UInt64, context: UnsafeMutableRawPointer,
    operation callback: @escaping GpuSharedVirtualPublish
  ) {
    self.group = group
    unsafe self.context = context
    unsafe publish = callback
    state.store(Self.live, ordering: .releasing)
  }

  /// Invoke the live adapter after checking that the publication names the
  /// group registered here and carries a complete device consumer. Missing
  /// publication state is a refusal before any table closure invocation.
  // Invariant: as for `publish`.
  @_semantics("tarwin.context.any")
  fileprivate func invoke(
    group: UInt64, publication: GpuSharedVirtualDevicePublication,
    publishSharedTable: () -> Bool
  ) -> GpuSharedVirtualDevicePublicationProof? {
    guard state.load(ordering: .acquiring) == Self.live, self.group == group,
      publication.consumer.valid, publication.consumer.device == group,
      let context = unsafe self.context, let publish = unsafe self.publish
    else { return nil }
    guard
      let proof = unsafe publish(context, publication, publishSharedTable),
      proof.consumer == publication.consumer,
      proof.pageBase == publication.pageBase,
      proof.permission == publication.permission
    else { return nil }
    return proof
  }
}

/// The fixed dispatch table beneath a kernel composition's already formed
/// `GpuSharedVirtualDevicePublish` function.
///
/// A PRI or ATS service knows the device group of the request. This table
/// turns that identity into the one pinned adapter for the group without
/// knowing the adapter's concrete IOMMU-model generic parameters. Neither
/// registration nor lookup allocates; lookup is an open-addressed probe in
/// fixed storage, never a scan of processes, PASIDs or unrelated device
/// state.
///
/// Entries are publish-once. Registration operations are serialized with one
/// another by the device-composition caller, but one registration may run
/// while device faults use older entries: publication is atomic at the
/// entry, and a group cannot have a binding whose fault could be published
/// before registration has completed. Removal and replacement are
/// deliberately absent. The adapter storage is pinned kernel composition
/// memory and remains able to answer after device removal; orderly
/// shared-virtual retirement removes the bindings first, so a live fault
/// publication never names a removed device.
@safe
public struct GpuSharedVirtualPublication: @unchecked Sendable {
  private let entries: UnsafeMutableBufferPointer<GpuSharedVirtualPublicationEntry>

  /// Construct the table over uninitialized `entries`, initializing every
  /// record here. The buffer must remain pinned while any copy of this value
  /// can be reached. An empty table is valid for a machine without
  /// shared-virtual devices; registration and publication both refuse it.
  // Invariant: no entry is read before this initialization publishes it;
  // afterwards every access is inside `entries.count` by construction.
  @_semantics("tarwin.context.any")
  public init(entries storage: UnsafeMutableBufferPointer<GpuSharedVirtualPublicationEntry>) {
    if let base = storage.baseAddress {
      for at in storage.indices {
        unsafe (base + at).initialize(to: GpuSharedVirtualPublicationEntry())
      }
    }
    unsafe entries = storage
  }

  /// Adopt storage already initialized by `init(entries:)` or by a live copy
  /// of this table. The value is only a veneer over caller-pinned storage.
  // Invariant: as for `init(entries:)`, with the storage already carrying
  // table records.
  @_semantics("tarwin.context.any")
  public init(continuing storage: UnsafeMutableBufferPointer<GpuSharedVirtualPublicationEntry>) {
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

  /// Register `context` and `publish` as the publication adapter of
  /// `group`. False means the group is invalid or already registered, or
  /// the fixed table is full; nothing is published then. Registration does
  /// not allocate, sleep or touch the memory manager. The caller registers
  /// a group before any shared-virtual binding of it is published and keeps
  /// the adapter pinned permanently, as the entry documentation requires.
  /// The device composition serializes registrations with one another;
  /// fault publications are the concurrent readers the entry publication
  /// protocol handles.
  // Invariant: the callback and context were supplied together for exactly
  // the pinned adapter object. The atomic state transition is this
  // function's only cross-processor publication. Until it succeeds the
  // plain fields are private to this registration; after it they are
  // immutable.
  @_semantics("tarwin.context.any")
  public func register(
    group: UInt64, context: UnsafeMutableRawPointer,
    publish callback: @escaping GpuSharedVirtualPublish
  ) -> Bool {
    let capacity = unsafe entries.count
    guard group != 0, capacity != 0 else { return false }
    var at = Self.probeStart(group: group, capacity: capacity)
    var probes = 0
    while probes < capacity {
      let state = unsafe entries[at].state.load(ordering: .acquiring)
      if state == GpuSharedVirtualPublicationEntry.empty {
        let (exchanged, _) = unsafe entries[at].state.compareExchange(
          expected: GpuSharedVirtualPublicationEntry.empty,
          desired: GpuSharedVirtualPublicationEntry.publishing,
          ordering: .acquiringAndReleasing)
        if exchanged {
          unsafe entries[at].publish(group: group, context: context, operation: callback)
          return true
        }
        at = at + 1 == capacity ? 0 : at + 1
        probes += 1
      } else {
        if state == GpuSharedVirtualPublicationEntry.live,
          unsafe entries[at].group == group
        { return false }
        at = at + 1 == capacity ? 0 : at + 1
        probes += 1
      }
    }
    return false
  }

  /// Dispatch one joint publication to the adapter registered for the
  /// consumer's device group. The returned proof must echo exactly the
  /// consumer, page and permission of the requested publication; mismatched
  /// or missing proof is refusal evidence for the memory owner even if a
  /// nonconforming adapter performed part of its device-side operation. A
  /// correct adapter prepares exact proof before committing the table edit,
  /// so the mismatch path exists only as integration-failure evidence.
  // Invariant: the adapter pointer is the pinned pointer published in its
  // entry; this veneer neither retains nor releases the object.
  @_semantics("tarwin.context.any")
  public func publish(
    _ publication: GpuSharedVirtualDevicePublication,
    publishSharedTable: () -> Bool
  ) -> GpuSharedVirtualDevicePublicationProof? {
    let capacity = unsafe entries.count
    let device = publication.consumer.device
    guard publication.consumer.valid, device != 0,
      publication.consumer.pasid != 0, capacity != 0
    else { return nil }
    var at = Self.probeStart(group: device, capacity: capacity)
    var probes = 0
    while probes < capacity {
      let state = unsafe entries[at].state.load(ordering: .acquiring)
      if state == GpuSharedVirtualPublicationEntry.empty { return nil }
      if state == GpuSharedVirtualPublicationEntry.live,
        unsafe entries[at].group == device
      {
        return unsafe entries[at].invoke(
          group: device, publication: publication,
          publishSharedTable: publishSharedTable)
      }
      at = at + 1 == capacity ? 0 : at + 1
      probes += 1
    }
    return nil
  }
}
