import TarwinDevice
import TarwinGPU

/// One registered doorbell aperture of an exact device-slot lease.
///
/// The offset and backing arrays are trusted enumeration evidence supplied
/// by the kernel composition. They are pinned and immutable while this
/// registration is live; the record only references them. Registration,
/// lookup and withdrawal all run under the device lock, so the plain fields
/// here are never published across processors without that lock's ordering.
/// The record itself remains in fixed storage and is reusable after exact
/// withdrawal: registry node serials and slot epochs do not repeat, so a
/// cleared or reused record cannot become evidence for a stale lease.
@safe
public struct GpuDoorbellBackingEntry: ~Copyable {
  fileprivate static let empty: UInt8 = 0
  fileprivate static let live: UInt8 = 1

  fileprivate var state: UInt8 = Self.empty
  fileprivate var lease = GroupLease(node: 0, group: 0, process: 0, epoch: 0)
  fileprivate var apertureIndex = 0
  fileprivate var pageBytes: UInt64 = 0
  fileprivate var count = 0
  fileprivate var offsets: UnsafePointer<UInt64>? = nil
  fileprivate var backing: UnsafePointer<DoorbellBacking>? = nil

  @_semantics("tarwin.context.any")
  public init() {}

  /// Publish the complete validated aperture record in an empty entry. The
  /// arrays capture nothing and storing their base pointers does not copy
  /// or allocate their contents.
  // Invariant: the arrays are pinned immutable enumeration storage while
  // the entry is live.
  @_semantics("tarwin.context.any")
  fileprivate mutating func publish(
    lease: GroupLease, apertureIndex: Int, pageBytes: UInt64,
    offsets: UnsafeBufferPointer<UInt64>, backing: UnsafeBufferPointer<DoorbellBacking>
  ) {
    self.lease = lease
    self.apertureIndex = apertureIndex
    self.pageBytes = pageBytes
    count = offsets.count
    unsafe self.offsets = offsets.baseAddress
    unsafe self.backing = backing.baseAddress
    state = Self.live
  }

  /// Move the complete live metadata of `other` into this entry while an
  /// open-addressing cluster is being repaired after withdrawal. Only the
  /// metadata moves; both arrays remain in their own pinned storage. The
  /// caller then clears `other`, so exactly one live record exists.
  // Invariant: as for `publish`; the device lock excludes lookup while the
  // cluster is repaired.
  @_semantics("tarwin.context.any")
  fileprivate mutating func copyPublished(from other: borrowing GpuDoorbellBackingEntry) {
    lease = other.lease
    apertureIndex = other.apertureIndex
    pageBytes = other.pageBytes
    count = other.count
    unsafe offsets = other.offsets
    unsafe backing = other.backing
    state = other.state
  }

  /// Make a withdrawn or moved-from entry empty. No probe may stop here
  /// while metadata is being copied; the device lock provides that
  /// exclusion, and `GpuDoorbellBackingTable.withdraw` repairs the cluster
  /// before returning.
  @_semantics("tarwin.context.any")
  fileprivate mutating func clear() {
    state = Self.empty
    lease = GroupLease(node: 0, group: 0, process: 0, epoch: 0)
    apertureIndex = 0
    pageBytes = 0
    count = 0
    unsafe offsets = nil
    unsafe backing = nil
  }

  /// Answer the backing of one exactly designated page, or nil when the
  /// offset is not in this aperture's enumeration. The offset list was
  /// validated strictly ascending before publication, so lookup is
  /// logarithmic in designations of this one aperture rather than a scan.
  // Invariant: as for `publish`.
  @_semantics("tarwin.context.any")
  fileprivate func backing(
    lease: GroupLease, apertureIndex: Int, offset: UInt64
  ) -> DoorbellBacking? {
    guard state == Self.live,
      self.lease == lease, self.apertureIndex == apertureIndex,
      pageBytes != 0, offset & (pageBytes - 1) == 0,
      let offsets = unsafe self.offsets, let backing = unsafe self.backing
    else { return nil }
    var low = 0
    var high = count
    while low < high {
      let middle = low + (high - low) / 2
      if unsafe offsets[middle] < offset { low = middle + 1 } else { high = middle }
    }
    guard low < count, unsafe offsets[low] == offset else { return nil }
    return unsafe backing[low]
  }
}

/// The fixed enumeration table beneath `DoorbellCallMachine.doorbellBacking`
/// (Tarwin.md section 22.3, decisions GP-044, GP-045 and GP-052).
///
/// A doorbell grant must decide from what the platform knows stands behind
/// the page, never from driver or client assertions. This table is where a
/// kernel composition records that trusted enumeration evidence beside the
/// range's slot lease. Registration binds the exact lease, registry node,
/// aperture geometry and sorted page designations in one fixed entry;
/// lookup resolves the exact lease and aperture again and binary-searches
/// only that aperture's page list. Neither operation allocates, sleeps or
/// scans unrelated designations.
///
/// `DoorbellCallMachine.doorbellBacking` is specified to run under the
/// device lock. The composition must register and withdraw under the same
/// lock. That serialization is what makes the plain records above coherent;
/// unlike the shared-virtual invalidation tables, this evidence is never
/// looked up after the device lock has been released. Withdrawal happens
/// only after the slot's doorbell grants have been revoked and the lease can
/// no longer become active again. Exact withdrawal clears the record for
/// reuse and repairs the open-addressing probe cluster, so repeated device
/// replacement over a long kernel lifetime cannot exhaust fixed storage.
@safe
public struct GpuDoorbellBackingTable: @unchecked Sendable {
  private let entries: UnsafeMutableBufferPointer<GpuDoorbellBackingEntry>

  /// Construct the table over uninitialized `entries`, initializing every
  /// record here. The buffer must remain pinned while any copy of this value
  /// can be reached. The composition sizes it for its maximum simultaneously
  /// registered apertures, ordinarily with spare entries as for its other
  /// open-addressed fixed tables; exhaustion is a registration refusal, never
  /// growth. An empty table is valid for a machine without doorbell devices;
  /// registration, lookup and withdrawal all refuse it.
  // Invariant: no entry is read before this initialization publishes it;
  // afterwards every access is inside `entries.count` by construction.
  @_semantics("tarwin.context.any")
  public init(entries storage: UnsafeMutableBufferPointer<GpuDoorbellBackingEntry>) {
    if let base = storage.baseAddress {
      for at in storage.indices {
        unsafe (base + at).initialize(to: GpuDoorbellBackingEntry())
      }
    }
    unsafe entries = storage
  }

  /// Adopt storage already initialized by `init(entries:)` or by a live copy
  /// of this table. The value is only a veneer over caller-pinned storage.
  // Invariant: as for `init(entries:)`, with the storage already carrying
  // table records.
  @_semantics("tarwin.context.any")
  public init(continuing storage: UnsafeMutableBufferPointer<GpuDoorbellBackingEntry>) {
    unsafe entries = storage
  }

  /// Avalanche-mix the kernel-controlled lease and aperture before choosing
  /// a probe position so adjacent epochs and aligned group identifiers do
  /// not collect in one chain. The constants are the SplitMix finalizer's
  /// odd multipliers; their exact values are part of the mixing function,
  /// not policy.
  @inline(__always)
  private static func probeStart(lease: GroupLease, apertureIndex: Int, capacity: Int) -> Int {
    var mixed = lease.group &+ (lease.epoch &* 0x9e37_79b9_7f4a_7c15)
    mixed ^= lease.node &* 0xbf58_476d_1ce4_e5b9
    mixed ^= UInt64(apertureIndex) &* 0x94d0_49bb_1331_11eb
    mixed ^= mixed >> 30
    mixed = mixed &* 0xbf58_476d_1ce4_e5b9
    mixed ^= mixed >> 27
    mixed = mixed &* 0x94d0_49bb_1331_11eb
    mixed ^= mixed >> 31
    return Int(mixed % UInt64(capacity))
  }

  /// True when `value` is in the circular inclusive probe interval from
  /// `start` through `end`.
  @inline(__always)
  private static func inProbeInterval(value: Int, start: Int, end: Int) -> Bool {
    if start <= end { return value >= start && value <= end }
    return value >= start || value <= end
  }

  /// Register the designated doorbell pages of one aperture of `node` under
  /// its exact slot `lease`. `offsets` and `backing` must have the same
  /// nonzero count; offsets are byte offsets in the aperture, strictly
  /// ascending, aligned to `pageBytes` and each naming one whole page inside
  /// the aperture. `backing[i]` is what stands behind the page at
  /// `offsets[i]`. Both arrays are borrowed for the registration's life and
  /// must be pinned immutable kernel storage until exact withdrawal.
  ///
  /// False means the lease or node is malformed or inconsistent, the
  /// aperture index or geometry is not the node's, the designation arrays
  /// are malformed, the aperture is already registered, or the fixed table
  /// is full; nothing is published then. Registration does not allocate,
  /// sleep or touch the device registry. The device composition calls this
  /// under the device lock after validating the active lease and before
  /// publishing the range handle, exactly as the table documentation
  /// requires.
  // Invariant: the arrays are pinned immutable enumeration storage while
  // the registration is live. The device lock is this table's only
  // cross-processor publication and exclusion mechanism.
  @_semantics("tarwin.context.any")
  public func register(
    lease: GroupLease, node: RegistryNode, apertureIndex: Int, pageBytes: UInt64,
    offsets: UnsafeBufferPointer<UInt64>, backing: UnsafeBufferPointer<DoorbellBacking>
  ) -> Bool {
    let capacity = unsafe entries.count
    guard capacity != 0, lease.node != 0, lease.group != 0, lease.process != 0,
      lease.epoch != 0, lease.node == node.id, node.device.group == lease.group,
      apertureIndex >= 0, apertureIndex < node.device.mmio.count,
      pageBytes != 0, pageBytes & (pageBytes - 1) == 0,
      offsets.count != 0, offsets.count == backing.count
    else { return false }
    let aperture = node.device.mmio[apertureIndex].range
    guard aperture.valid(), deviceAligned(aperture.base, pageBytes),
      aperture.length >= pageBytes
    else { return false }
    var previous: UInt64? = nil
    for index in offsets.indices {
      let offset = unsafe offsets[index]
      guard offset & (pageBytes - 1) == 0, offset <= aperture.length - pageBytes else {
        return false
      }
      if let last = previous, last >= offset { return false }
      previous = offset
    }

    var at = Self.probeStart(lease: lease, apertureIndex: apertureIndex, capacity: capacity)
    var probes = 0
    while probes < capacity {
      if unsafe entries[at].state == GpuDoorbellBackingEntry.empty {
        unsafe entries[at].publish(
          lease: lease, apertureIndex: apertureIndex, pageBytes: pageBytes,
          offsets: offsets, backing: backing)
        return true
      }
      if unsafe entries[at].lease == lease,
        unsafe entries[at].apertureIndex == apertureIndex
      { return false }
      at = at + 1 == capacity ? 0 : at + 1
      probes += 1
    }
    return false
  }

  /// The backing evidence of the designated page at `offset` of
  /// `apertureIndex` under `lease`, or nil when no live registration names
  /// exactly that lease, node, aperture and page. The registry node is
  /// checked against the lease again so a stale or foreign node value cannot
  /// substitute for the enumeration the lease was registered with.
  // Invariant: the entry's arrays are the pinned arrays published with it;
  // this veneer neither retains nor releases them.
  @_semantics("tarwin.context.any")
  public func backing(
    lease: GroupLease, node: RegistryNode, apertureIndex: Int, offset: UInt64
  ) -> DoorbellBacking? {
    let capacity = unsafe entries.count
    guard capacity != 0, lease.node == node.id, node.device.group == lease.group,
      apertureIndex >= 0, apertureIndex < node.device.mmio.count
    else { return nil }
    var at = Self.probeStart(lease: lease, apertureIndex: apertureIndex, capacity: capacity)
    var probes = 0
    while probes < capacity {
      if unsafe entries[at].state == GpuDoorbellBackingEntry.empty { return nil }
      if unsafe entries[at].lease == lease,
        unsafe entries[at].apertureIndex == apertureIndex
      {
        return unsafe entries[at].backing(
          lease: lease, apertureIndex: apertureIndex, offset: offset)
      }
      at = at + 1 == capacity ? 0 : at + 1
      probes += 1
    }
    return nil
  }

  /// Withdraw exactly the registration of `lease`, `node` and
  /// `apertureIndex`, making its fixed entry reusable. False means no such
  /// live registration exists and the table is unchanged. The composition
  /// calls this under the device lock only after the slot's doorbell grants
  /// have been revoked; withdrawal itself does not unmap them.
  ///
  /// The probe cluster is repaired before return. Entries after the vacancy
  /// whose own probe path crosses it move into the vacancy, leaving an empty
  /// only at the cluster's end. Every other live registration therefore
  /// remains reachable by the same probe rule without allocating replacement
  /// storage or scanning any designation array.
  // Invariant: copying moves only fixed metadata; the pinned enumeration
  // arrays themselves are neither moved nor deallocated here.
  @_semantics("tarwin.context.any")
  public func withdraw(
    lease: GroupLease, node: RegistryNode, apertureIndex: Int
  ) -> Bool {
    let capacity = unsafe entries.count
    guard capacity != 0, lease.node == node.id, node.device.group == lease.group,
      apertureIndex >= 0, apertureIndex < node.device.mmio.count
    else { return false }
    var hole = Self.probeStart(lease: lease, apertureIndex: apertureIndex, capacity: capacity)
    var probes = 0
    var found = false
    while probes < capacity {
      if unsafe entries[hole].state == GpuDoorbellBackingEntry.empty { return false }
      if unsafe entries[hole].lease == lease,
        unsafe entries[hole].apertureIndex == apertureIndex
      {
        found = true
        break
      }
      hole = hole + 1 == capacity ? 0 : hole + 1
      probes += 1
    }
    guard found else { return false }

    let end = hole
    var scan = hole + 1 == capacity ? 0 : hole + 1
    while scan != end, unsafe entries[scan].state == GpuDoorbellBackingEntry.live {
      let home = Self.probeStart(
        lease: unsafe entries[scan].lease, apertureIndex: unsafe entries[scan].apertureIndex,
        capacity: capacity)
      if Self.inProbeInterval(value: hole, start: home, end: scan) {
        unsafe entries[hole].copyPublished(from: unsafe entries[scan])
        hole = scan
      }
      scan = scan + 1 == capacity ? 0 : scan + 1
    }
    unsafe entries[hole].clear()
    return true
  }
}

/// The production machine-composition boundary for doorbell backing
/// evidence (Tarwin.md section 22.3, decisions GP-044 and GP-045).
///
/// A composing kernel machine supplies the pinned table it populated from
/// trusted device enumeration. It then inherits the exact
/// `DoorbellCallMachine.doorbellBacking` witness rather than restating the
/// lookup beside the grant provider. This boundary decides only what stands
/// behind the designated page; translation enforcement and the platform's
/// mapping operation remain their own machine hooks.
public protocol GpuDoorbellBackingServiceMachine: DoorbellCallMachine {
  /// The kernel composition's fixed doorbell-enumeration table. The table
  /// value is a copyable veneer over pinned storage, exactly as its
  /// initializer defines.
  var gpuDoorbellBackings: GpuDoorbellBackingTable { get }
}

extension GpuDoorbellBackingServiceMachine {
  /// Resolve backing through the composition's one registered-enumeration
  /// table. The hook runs under the device lock, so it performs only the
  /// table's bounded fixed-storage probe and the entry's binary search; it
  /// never allocates, sleeps or reenters device registration.
  @_semantics("tarwin.context.any")
  public func doorbellBacking(
    lease: GroupLease, node: RegistryNode, apertureIndex: Int, offset: UInt64
  ) -> DoorbellBacking? {
    gpuDoorbellBackings.backing(
      lease: lease, node: node, apertureIndex: apertureIndex, offset: offset)
  }
}
