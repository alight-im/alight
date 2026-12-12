// Shared-virtual-addressing enablement evidence: the gate between the PCI
// feature programming that turns ATS/PRI/PASID on for one function and the
// kernel's `SvaDomain.bind` (Tarwin.md section 13.12, section 19.4 rule 5;
// DeviceKit.md section 10.1). A binding is meaningless on a function whose
// ATS is disabled — the device has no address translation cache to
// invalidate and no page-request channel to service — so the bind boundary
// must prove the exact live lease completed SVA enablement before the
// IOMMU install is touched, and the enablement must survive in fixed
// storage until teardown, because teardown is forbidden while bindings
// live.
//
// Nothing here allocates, scans or trusts a driver-restated capability:
// the composition records enablement once, from the exact serialized
// completion of the feature programmer's enable operation, indexed by the
// device node.

/// The enablement evidence of one function's shared-virtual addressing.
/// `lease` is the exact slot lease whose driver instance completed the
/// enable sequence; a restart's new epoch must re-enable because the
/// replacement driver renegotiates the device feature. `pasidWidthBits` is
/// the widest common PASID width the admission decision selected, and
/// `translationUnitShift` the exact smallest-translation-unit field the
/// ATS control register carries. Both are retained because bind admission
/// is decided against them, never against a restated capability.
public struct SvaEnablement: Equatable, Sendable {
  public let lease: GroupLease
  public let translationUnitShift: UInt8
  public let pasidWidthBits: UInt8

  public init?(lease: GroupLease, translationUnitShift: UInt8, pasidWidthBits: UInt8) {
    guard translationUnitShift >= 12, translationUnitShift <= 43,
      pasidWidthBits >= 1, pasidWidthBits <= 20,
      lease.node != 0, lease.group != 0, lease.process != 0, lease.epoch != 0
    else { return nil }
    self.lease = lease
    self.translationUnitShift = translationUnitShift
    self.pasidWidthBits = pasidWidthBits
  }

  /// Whether a binding of `pasid` under exactly this lease may be
  /// installed. The PASID must fit the width the device was enabled with:
  /// PCIe carries PASID values 0..<(1 << width) and PASID zero is never a
  /// binding (DV-017). The lease must match exactly — a stale driver
  /// instance's consent never inherits the replacement's enablement, and
  /// the replacement never inherits the dead instance's.
  public func admits(lease: GroupLease, pasid: UInt32) -> Bool {
    guard lease == self.lease, pasid != 0 else { return false }
    return UInt64(pasid) < (UInt64(1) << UInt64(pasidWidthBits))
  }
}

public enum SvaGateDisableAnswer: Equatable {
  /// The node's exact enablement record is erased; the function's ATS,
  /// PRI and PASID state is now the feature programmer's disabled end.
  case disabled
  /// No record existed: teardown of an already-disabled function is a
  /// completed operation, because disablement is the terminal state the
  /// operation exists to reach.
  case alreadyDisabled
  /// The record belongs to a different lease. A dead driver instance's
  /// teardown never erases the replacement's live enablement.
  case leaseMismatch
  /// Live or quarantined bindings still translate through this
  /// enablement. Disablement begins only after every binding of the node
  /// has completed the mandatory retirement order; erasing the evidence
  /// earlier would let a re-enable contradict translations the retiring
  /// device cache still holds.
  case bindingsLive
}

/// One record of the gate's fixed storage.
private struct SvaEnablementRecord: Equatable {
  var lease = GroupLease(node: 1, group: 1, process: 1, epoch: 1)
  var shift: UInt8 = 12
  var width: UInt8 = 1
}

/// Fixed-storage gate indexed by device node. The caller pins the storage
/// and serializes every access under the same device lock that serializes
/// feature programming and binding; one slot per node, an indexed probe per
/// operation, no scan anywhere.
public struct SvaEnablementGate: ~Copyable {
  public static let maximumCapacity = 1024
  public let capacity: Int
  // Invariant: both regions lie in the storage given at construction,
  // which outlives the gate; slot `i` is meaningful exactly when bit `i`
  // of `occupied` is set, and a meaningful slot is the evidence of exactly
  // the node its index entry names.
  private let records: UnsafeMutablePointer<SvaEnablementRecord>
  private let byNode: IndexTable
  private var occupied = InlineArray<16, UInt64>(repeating: 0)
  private let ownedStorage: UnsafeMutableRawPointer?

  public static func storageBytes(capacity: Int) -> Int? {
    guard capacity > 0, capacity <= maximumCapacity else { return nil }
    return StorageCarver.bytes(SvaEnablementRecord.self, capacity)
      + StorageCarver.bytes(Int32.self, StorageCarver.tableSlots(capacity))
  }

  /// `storage` is exclusively the gate's from here on: at least
  /// `storageBytes(capacity:)` bytes at a 16-byte aligned address, kept
  /// mapped for as long as the gate exists. It starts empty.
  public init?(capacity: Int, storage: UnsafeMutableRawBufferPointer) {
    self.init(capacity: capacity, storage: storage, owned: nil)
  }

  init?(capacity: Int, storage: UnsafeMutableRawBufferPointer, owned: UnsafeMutableRawPointer?) {
    guard capacity > 0, capacity <= Self.maximumCapacity,
      let bytes = Self.storageBytes(capacity: capacity),
      let base = storage.baseAddress, storage.count >= bytes, UInt(bitPattern: base) & 15 == 0
    else { return nil }
    self.capacity = capacity
    var carver = StorageCarver(base: base)
    records = carver.carve(SvaEnablementRecord.self, capacity, SvaEnablementRecord())
    byNode = carver.table(capacity)
    ownedStorage = owned
  }

  deinit {
    // Invariant: non-nil only for the hosted constructor, which allocated
    // exactly this region and gave it to no one else.
    ownedStorage?.deallocate()
  }

  private func isOccupied(_ slot: Int) -> Bool {
    occupied[slot >> 6] & (1 << UInt64(slot & 63)) != 0
  }

  private func slot(forNode node: UInt64) -> Int? {
    byNode.find(mix(node)) { isOccupied(Int($0)) && records[Int($0)].lease.node == node }
      .map { Int($0) }
  }

  /// The enablement evidence of one node, or nil when the function's SVA
  /// features are not enabled. Nil is fail-closed: bind admission never
  /// guesses capability.
  public func evidence(forNode node: UInt64) -> SvaEnablement? {
    guard node != 0, let slot = slot(forNode: node) else { return nil }
    let record = records[slot]
    return SvaEnablement(
      lease: record.lease, translationUnitShift: record.shift, pasidWidthBits: record.width)
  }

  /// Whether a binding of `pasid` under exactly `lease` may be installed,
  /// in one indexed probe.
  public func admits(lease: GroupLease, pasid: UInt32) -> Bool {
    evidence(forNode: lease.node)?.admits(lease: lease, pasid: pasid) ?? false
  }

  /// Record the completed enable sequence of one exact lease. The
  /// composition calls this only after the feature programmer's enable
  /// operation completed — live control reread, ATS enabled last — never
  /// from discovery capability facts alone. Re-recording identical
  /// evidence is the same completed operation and answers true; different
  /// evidence for an already-enabled node is refused rather than
  /// overwriting live translations' foundation. A full gate refuses:
  /// capacity is machine shape, never a reason to drop another node's
  /// evidence.
  public mutating func enable(
    lease: GroupLease, translationUnitShift: UInt8, pasidWidthBits: UInt8
  ) -> Bool {
    guard
      let evidence = SvaEnablement(
        lease: lease, translationUnitShift: translationUnitShift, pasidWidthBits: pasidWidthBits)
    else { return false }
    if let slot = slot(forNode: lease.node) {
      let record = records[slot]
      return record.lease == lease && record.shift == translationUnitShift
        && record.width == pasidWidthBits
    }
    for word in 0..<16 where occupied[word] != .max {
      let slot = word * 64 + (~occupied[word]).trailingZeroBitCount
      guard slot < capacity else { return false }
      records[slot].lease = lease
      records[slot].shift = evidence.translationUnitShift
      records[slot].width = evidence.pasidWidthBits
      occupied[slot >> 6] |= 1 << UInt64(slot & 63)
      byNode.insert(mix(lease.node), Int32(slot))
      return true
    }
    return false
  }

  /// Erase one node's enablement at feature teardown. `bindingsLive` is
  /// the composition's exact evidence of whether any binding of this node
  /// — bound, retiring or quarantined — still exists in the domain the
  /// lease's group serves: while one does, the translations the device
  /// cache may still hold are walked through this enablement and the
  /// evidence stays. The erase requires the exact recorded lease, so a
  /// dead driver instance's late teardown cannot erase the replacement's
  /// enablement and the replacement's teardown cannot erase evidence it
  /// never made. Absent evidence is already the terminal state.
  public mutating func disable(lease: GroupLease, bindingsLive: Bool) -> SvaGateDisableAnswer {
    guard let slot = slot(forNode: lease.node) else { return .alreadyDisabled }
    guard records[slot].lease == lease else { return .leaseMismatch }
    guard !bindingsLive else { return .bindingsLive }
    byNode.remove(mix(lease.node), Int32(slot)) { mix(records[Int($0)].lease.node) }
    occupied[slot >> 6] &= ~(1 << UInt64(slot & 63))
    return .disabled
  }

  /// Whether the node has any enablement record, including one whose
  /// bindings have not yet finished retiring. Teardown uses this to know
  /// the disable operation remains incomplete.
  public func isEnabled(node: UInt64) -> Bool {
    slot(forNode: node) != nil
  }
}

#if !hasFeature(Embedded)
  extension SvaEnablementGate {
    /// Hosted convenience: a gate over storage it allocates and frees.
    public init?(capacity: Int) {
      guard let bytes = Self.storageBytes(capacity: capacity) else { return nil }
      let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 16)
      self.init(capacity: capacity, storage: storage, owned: storage.baseAddress)
    }
  }
#endif
