// §23.4 ownership of GICv4.1 direct-injection routes.
//
// The physical ITS command layer treats a device/event pair, a target vPE
// and the guest-visible LPI as independent operands. A machine cannot treat
// the pair that way: it is the hardware routing key. Mapping the same key
// twice would make an assigned device's MSI delivery depend on which stale
// command the ITS consumed last, and removing software bookkeeping while the
// physical route remains would let a later route inherit pending state. This
// table is the serialized owner that gives every physical route of one ITS
// command domain one software lifecycle. When a machine has several physical
// ITS blocks, each block's owner is distinct because device identifiers are
// ITS-scoped; vPE identifiers remain machine-wide.
//
// The table is pinned fixed-capacity storage and allocates nothing. Keys are
// open-addressed so lookup, insertion and removal do not scan the history of
// commands already issued; deletion uses backward-shift repair rather than a
// tombstone whose cost would grow with the machine's uptime. Hardware writes
// remain the physical coordinator's transaction: a clean publication failure
// consumes no ownership, while lost completion evidence quarantines the key
// because silicon may or may not have applied the command.

/// The proven delivery state of one physical route.
public enum GICv4DirectRouteState: UInt8, Equatable, Sendable {
  /// The physical ITS accepted the route and its synchronizing VSYNC.
  case direct = 1
  /// Completion evidence was lost after the route command became visible.
  /// Software cannot know whether the key still routes to the recorded vPE;
  /// reuse or teardown is refused until the physical ITS is reset.
  case quarantined = 2
}

/// A snapshot of one machine-owned physical route. The machine slot is the
/// direct-injection identity of `GICv4VpeRegistry`, deliberately distinct
/// from both a guest-local vCPU index and the physical CPU on which that vPE
/// currently executes.
public struct GICv4DirectRoute: Equatable, Sendable {
  public let device: UInt32
  public let event: UInt32
  public let vpeSlot: Int
  public let vpeID: UInt16
  public let intid: UInt32
  public let state: GICv4DirectRouteState
}

public enum GICv4DirectRouteMapResult: Equatable {
  case mapped, duplicate, targetInUse, full, invalid, rejected, quarantined
}

public enum GICv4DirectRouteMoveResult: Equatable {
  case moved, missing, targetInUse, invalid, rejected, quarantined
}

public enum GICv4DirectRouteInvalidateResult: Equatable {
  case invalidated, missing, rejected, quarantined
}

public enum GICv4DirectRouteDiscardResult: Equatable {
  case discarded, missing, rejected, quarantined
}

/// The physical-route owner for one ITS command domain behind the vGICv4
/// direct-or-software decision. The caller supplies pinned machine memory in
/// `init`; the table does not own or free that memory. All mutation is
/// expected on the machine's serialized hypervisor lane, and copies of this
/// value must not be used to create a second serialized owner of the same storage.
/// Assignment teardown must discard or move every route targeting a vPE
/// before that vPE is unmapped; route ownership is proof of the interrupt
/// key, not a licence to keep a stale execution target alive.
public struct GICv4DirectRoutes {
  private static let emptyState = UInt8(0)

  private struct Record {
    var device: UInt32 = 0
    var event: UInt32 = 0
    var vpeSlot: UInt32 = 0
    var vpeID: UInt16 = 0
    var intid: UInt32 = 0
    var state: UInt8 = GICv4DirectRoutes.emptyState
    /// Slot in `reverseOwners` naming this record. Keeping the back pointer
    /// beside the record lets primary-table probe repair update reverse
    /// ownership in constant time instead of rediscovering the reverse key.
    var reverseSlot: UInt = 0
  }

  public let capacity: Int
  public private(set) var routesInUse = 0
  public private(set) var quarantinedRoutes = 0
  private let records: UnsafeMutableBufferPointer<Record>
  /// Dense reverse-index slots. Zero is empty; a nonzero value is the owning
  /// record index plus one. Keeping this index beside the primary key table
  /// makes redistributor invalidation by (vPE slot, INTID) independent of how
  /// many routes the command domain owns.
  private let reverseOwners: UnsafeMutableBufferPointer<UInt>

  /// Alignment the caller-pinned storage base must have.
  public static var storageAlignment: Int {
    max(MemoryLayout<Record>.alignment, MemoryLayout<UInt>.alignment)
  }

  private static func aligned(_ value: UInt64, alignment: UInt64) -> UInt64 {
    (value + alignment - 1) & ~(alignment - 1)
  }

  /// Bytes of pinned storage required for a power-of-two route capacity.
  /// Nil means the capacity is zero, is not a power of two, or cannot be
  /// represented without overflowing this machine's address arithmetic.
  public static func storageBytes(capacity: Int) -> Int? {
    guard capacity > 0, capacity & (capacity - 1) == 0 else { return nil }
    let width = UInt64(capacity)
    let recordBytes = UInt64(MemoryLayout<Record>.stride).multipliedReportingOverflow(by: width)
    let ownerBytes = UInt64(MemoryLayout<UInt>.stride).multipliedReportingOverflow(by: width)
    guard !recordBytes.overflow, !ownerBytes.overflow else { return nil }
    let alignmentMask = UInt64(MemoryLayout<UInt>.alignment - 1)
    let padded = recordBytes.partialValue.addingReportingOverflow(alignmentMask)
    guard !padded.overflow else { return nil }
    let alignedRecordsEnd = padded.partialValue & ~alignmentMask
    let required = alignedRecordsEnd.addingReportingOverflow(ownerBytes.partialValue)
    guard !required.overflow, required.partialValue <= UInt64(Int.max) else { return nil }
    return Int(required.partialValue)
  }

  /// Create an empty route table in the prefix of pinned `storage`. The
  /// memory must be machine memory unused by any other object; construction
  /// initializes the whole prefix described by `storageBytes`.
  @unsafe public init?(storage: UnsafeMutableRawBufferPointer, capacity: Int) {
    guard storage.baseAddress != nil,
      UInt(bitPattern: storage.baseAddress) & UInt(Self.storageAlignment - 1) == 0,
      let required = Self.storageBytes(capacity: capacity),
      storage.count >= required
    else { return nil }
    self.capacity = capacity
    var offset = 0
    func table<Entry>(_ type: Entry.Type, _ count: Int) -> UnsafeMutableBufferPointer<Entry> {
      let base = unsafe storage.baseAddress.unsafelyUnwrapped
      let alignedOffset = Int(
        Self.aligned(UInt64(offset), alignment: UInt64(MemoryLayout<Entry>.alignment)))
      let start = unsafe base.advanced(by: alignedOffset)
      offset = alignedOffset + MemoryLayout<Entry>.stride * count
      return unsafe UnsafeMutableBufferPointer(
        start: start.bindMemory(to: Entry.self, capacity: count), count: count)
    }
    records = table(Record.self, capacity)
    reverseOwners = table(UInt.self, capacity)
    unsafe records.initialize(repeating: Record())
    unsafe reverseOwners.initialize(repeating: 0)
  }

  private static func validIntid(_ intid: UInt32, tableBits: UInt8) -> Bool {
    guard tableBits >= 14 && tableBits <= 32 else { return false }
    return GICv4Command.isArchitecturalLpi(intid)
      && UInt64(intid) < UInt64(1) << UInt64(tableBits)
  }

  private static func validTarget(vpeSlot: Int, vpe: GICv4Vpe) -> Bool {
    guard vpe.residency != .unmapped, vpeSlot >= 0 else { return false }
    return UInt64(vpeSlot) <= UInt64(UInt32.max)
  }

  private static func hash(device: UInt32, event: UInt32) -> Int {
    // SplitMix-style final mixing of the two architectural key words. This is
    // not a secrecy boundary; it only distributes machine-owned keys evenly
    // in the fixed table so adversarially adjacent event numbers do not form
    // one long probe chain.
    var mixed = UInt64(device) &* 0x9e37_79b9_7f4a_7c15
    mixed ^= UInt64(event) &* 0xc2b2_ae3d_27d4_eb4f
    mixed ^= mixed >> 29
    mixed &*= 0xbf58_476d_1ce4_e5b9
    mixed ^= mixed >> 32
    return Int(truncatingIfNeeded: mixed)
  }

  private func home(device: UInt32, event: UInt32) -> Int {
    Self.hash(device: device, event: event) & (capacity - 1)
  }

  /// Find a key or the first empty slot its probe chain reaches. Nil means
  /// the table is full and the key was not found after a complete bounded
  /// circuit. Because deletion leaves no tombstones, the first empty slot is
  /// both a negative-lookup terminator and the correct insertion point.
  private func locate(device: UInt32, event: UInt32) -> (index: Int, occupied: Bool)? {
    var index = home(device: device, event: event)
    for _ in 0..<capacity {
      let record = records[index]
      if record.state == Self.emptyState { return (index, false) }
      if record.device == device && record.event == event { return (index, true) }
      index = (index + 1) & (capacity - 1)
    }
    return nil
  }

  private func reverseHome(vpeSlot: UInt32, intid: UInt32) -> Int {
    Self.hash(device: vpeSlot, event: intid) & (capacity - 1)
  }

  /// Find a reverse key or the first empty reverse-index slot its probe
  /// chain reaches. Occupied reverse entries store their owning record index
  /// plus one, so zero remains the empty marker and no tombstone ever
  /// accumulates machine history.
  private func locateReverse(vpeSlot: UInt32, intid: UInt32)
    -> (index: Int, recordIndex: Int, occupied: Bool)?
  {
    var index = reverseHome(vpeSlot: vpeSlot, intid: intid)
    for _ in 0..<capacity {
      let owner = reverseOwners[index]
      if owner == 0 { return (index, -1, false) }
      let recordIndex = Int(owner - 1)
      if recordIndex >= 0 && recordIndex < records.count {
        let record = records[recordIndex]
        if record.vpeSlot == vpeSlot && record.intid == intid {
          return (index, recordIndex, true)
        }
      }
      index = (index + 1) & (capacity - 1)
    }
    return nil
  }

  private mutating func insertReverse(recordIndex: Int) {
    let record = records[recordIndex]
    guard
      let location = locateReverse(vpeSlot: record.vpeSlot, intid: record.intid),
      !location.occupied
    else {
      preconditionFailure("GICv4 direct-route reverse index lost its ownership invariant")
    }
    reverseOwners[location.index] = UInt(recordIndex + 1)
    records[recordIndex].reverseSlot = UInt(location.index)
  }

  /// Remove one reverse entry and repair its probe chain with the same
  /// backward-shift rule as the primary table. This operation is internal
  /// evidence maintenance rather than a hardware transaction, so preserving
  /// the invariant is mandatory even when the public removal later continues.
  private mutating func removeReverse(vpeSlot: UInt32, intid: UInt32) {
    guard let found = locateReverse(vpeSlot: vpeSlot, intid: intid), found.occupied else {
      preconditionFailure("GICv4 direct-route reverse index missed a live route")
    }
    reverseOwners[found.index] = 0

    var hole = found.index
    var cursor = (hole + 1) & (capacity - 1)
    while reverseOwners[cursor] != 0 {
      let ownerIndex = Int(reverseOwners[cursor] - 1)
      guard ownerIndex >= 0 && ownerIndex < records.count else {
        preconditionFailure("GICv4 direct-route reverse index names no record")
      }
      let candidate = records[ownerIndex]
      let candidateHome = reverseHome(vpeSlot: candidate.vpeSlot, intid: candidate.intid)
      let canMove = hole < cursor
        ? candidateHome <= hole || candidateHome > cursor
        : candidateHome <= hole && candidateHome > cursor
      if canMove {
        reverseOwners[hole] = reverseOwners[cursor]
        records[ownerIndex].reverseSlot = UInt(hole)
        reverseOwners[cursor] = 0
        hole = cursor
      }
      cursor = (cursor + 1) & (capacity - 1)
    }
  }

  private func snapshot(_ record: Record) -> GICv4DirectRoute? {
    guard let state = GICv4DirectRouteState(rawValue: record.state) else { return nil }
    return GICv4DirectRoute(
      device: record.device, event: record.event, vpeSlot: Int(record.vpeSlot),
      vpeID: record.vpeID, intid: record.intid, state: state)
  }

  /// The current snapshot of the physical route owned by one device/event
  /// key, or nil when the machine has no direct-injection ownership for it.
  public func route(device: UInt32, event: UInt32) -> GICv4DirectRoute? {
    guard let found = locate(device: device, event: event), found.occupied else { return nil }
    return snapshot(records[found.index])
  }

  /// Reverse a direct-injection target to the physical route using it. This
  /// is the lookup performed on the redistributor-invalidation lane after the
  /// machine has translated a guest CPU into its vPE slot; it is a dense
  /// index operation rather than a scan of every route in the domain.
  public func route(vpeSlot: Int, intid: UInt32) -> GICv4DirectRoute? {
    guard vpeSlot >= 0, UInt64(vpeSlot) <= UInt64(UInt32.max),
      let found = locateReverse(vpeSlot: UInt32(vpeSlot), intid: intid), found.occupied
    else { return nil }
    return snapshot(records[found.recordIndex])
  }

  private mutating func insert(
    at index: Int, device: UInt32, event: UInt32, vpeSlot: Int, vpe: GICv4Vpe,
    intid: UInt32, state: GICv4DirectRouteState
  ) {
    records[index] = Record(
      device: device, event: event, vpeSlot: UInt32(vpeSlot), vpeID: vpe.id,
      intid: intid, state: state.rawValue, reverseSlot: 0)
    insertReverse(recordIndex: index)
    routesInUse += 1
    if state == .quarantined { quarantinedRoutes += 1 }
  }

  private mutating func markQuarantined(at index: Int) {
    guard records[index].state != GICv4DirectRouteState.quarantined.rawValue else { return }
    records[index].state = GICv4DirectRouteState.quarantined.rawValue
    quarantinedRoutes += 1
  }

  /// Remove the record at `index` and repair its probe chain by moving later
  /// records backward when their home position requires it. This is more
  /// expensive than leaving a tombstone for that one removal, but keeps every
  /// later lookup bounded by the live table shape rather than by how many
  /// routes the machine has discarded since boot.
  private mutating func remove(at index: Int) {
    if records[index].state == GICv4DirectRouteState.quarantined.rawValue {
      quarantinedRoutes -= 1
    }
    let removedVpeSlot = records[index].vpeSlot
    let removedIntid = records[index].intid
    removeReverse(vpeSlot: removedVpeSlot, intid: removedIntid)
    records[index] = Record()
    routesInUse -= 1

    var hole = index
    var cursor = (hole + 1) & (capacity - 1)
    while records[cursor].state != Self.emptyState {
      let candidate = records[cursor]
      let candidateHome = home(device: candidate.device, event: candidate.event)
      // A candidate may move into the hole when its home is outside the
      // circular probe interval after the hole and through its current slot.
      // Moving it preserves the first-empty termination of every chain that
      // passed through the removed slot.
      let canMove = hole < cursor
        ? candidateHome <= hole || candidateHome > cursor
        : candidateHome <= hole && candidateHome > cursor
      if canMove {
        records[hole] = candidate
        reverseOwners[Int(candidate.reverseSlot)] = UInt(hole + 1)
        records[cursor] = Record()
        hole = cursor
      }
      cursor = (cursor + 1) & (capacity - 1)
    }
  }

  /// Mirror one assigned-device route onto the physical ITS and own its key.
  /// Success, clean refusal and unknown completion are distinguished exactly:
  /// only success publishes direct-delivery evidence; only unknown completion
  /// retains a quarantined key. Duplicate device/event ownership and target
  /// aliases are both refused before any command is emitted: direct
  /// invalidation is addressed by target and INTID, so one direct target must
  /// reverse to exactly one physical route.
  public mutating func mapRoute<Queue: GICv4PhysicalCommandQueue>(
    device: UInt32, event: UInt32, vpeSlot: Int, vpe: GICv4Vpe, intid: UInt32,
    tableBits: UInt8, coordinator: inout GICv4DirectInjectionCoordinator<Queue>
  ) -> GICv4DirectRouteMapResult {
    guard Self.validIntid(intid, tableBits: tableBits), Self.validTarget(vpeSlot: vpeSlot, vpe: vpe)
    else { return .invalid }
    guard let location = locate(device: device, event: event) else { return .full }
    guard !location.occupied else { return .duplicate }
    // Direct redistributor invalidation is addressed only by target and
    // INTID, so direct routes may not alias one target interrupt even when
    // their physical device/event keys are distinct.
    guard
      let reverseLocation = locateReverse(vpeSlot: UInt32(vpeSlot), intid: intid)
    else { return .full }
    guard !reverseLocation.occupied else { return .targetInUse }

    let evidenceWasLost = coordinator.completionEvidenceLost
    let mapped = coordinator.mapRoute(device: device, event: event, vpe: vpe, intid: intid)
    if mapped {
      insert(
        at: location.index, device: device, event: event, vpeSlot: vpeSlot, vpe: vpe,
        intid: intid, state: .direct)
      return .mapped
    }
    if !evidenceWasLost && coordinator.completionEvidenceLost {
      insert(
        at: location.index, device: device, event: event, vpeSlot: vpeSlot, vpe: vpe,
        intid: intid, state: .quarantined)
      return .quarantined
    }
    return .rejected
  }

  /// Retarget a proven direct route after the guest retargeted its vLPI.
  /// The software target changes only after the physical VMOVI transaction
  /// completes. If completion evidence is lost, the old target remains in the
  /// snapshot and the key is quarantined: either hardware outcome is possible,
  /// and presenting the new one as proven would be stronger evidence than the
  /// machine has.
  public mutating func moveRoute<Queue: GICv4PhysicalCommandQueue>(
    device: UInt32, event: UInt32, vpeSlot: Int, vpe: GICv4Vpe,
    coordinator: inout GICv4DirectInjectionCoordinator<Queue>
  ) -> GICv4DirectRouteMoveResult {
    guard Self.validTarget(vpeSlot: vpeSlot, vpe: vpe) else { return .invalid }
    guard let found = locate(device: device, event: event), found.occupied else { return .missing }
    guard records[found.index].state == GICv4DirectRouteState.direct.rawValue else {
      return .rejected
    }
    if let reverse = locateReverse(
      vpeSlot: UInt32(vpeSlot), intid: records[found.index].intid),
      reverse.occupied, reverse.recordIndex != found.index
    {
      return .targetInUse
    }

    let evidenceWasLost = coordinator.completionEvidenceLost
    let moved = coordinator.moveRoute(device: device, event: event, vpe: vpe)
    if moved {
      let oldVpeSlot = records[found.index].vpeSlot
      let intid = records[found.index].intid
      removeReverse(vpeSlot: oldVpeSlot, intid: intid)
      records[found.index].vpeSlot = UInt32(vpeSlot)
      records[found.index].vpeID = vpe.id
      insertReverse(recordIndex: found.index)
      return .moved
    }
    if !evidenceWasLost && coordinator.completionEvidenceLost {
      markQuarantined(at: found.index)
      return .quarantined
    }
    return .rejected
  }

  /// Invalidate the physical route's cached interrupt configuration after
  /// its newer table byte has been published. Unknown completion quarantines
  /// the key because the machine can no longer prove that direct delivery is
  /// using the newer priority and enable state.
  public mutating func invalidateRoute<Queue: GICv4PhysicalCommandQueue>(
    device: UInt32, event: UInt32,
    coordinator: inout GICv4DirectInjectionCoordinator<Queue>
  ) -> GICv4DirectRouteInvalidateResult {
    guard let found = locate(device: device, event: event), found.occupied else { return .missing }
    guard records[found.index].state == GICv4DirectRouteState.direct.rawValue else {
      return .rejected
    }
    let evidenceWasLost = coordinator.completionEvidenceLost
    let invalidated = coordinator.invalidateRoute(
      device: device, event: event, vpeID: records[found.index].vpeID)
    if invalidated { return .invalidated }
    if !evidenceWasLost && coordinator.completionEvidenceLost {
      markQuarantined(at: found.index)
      return .quarantined
    }
    return .rejected
  }

  /// Discard a proven route and release its key only after the physical ITS
  /// completes the discard. Unknown completion leaves ownership quarantined
  /// instead: a later route must not inherit a physical key whose pending
  /// state this machine could not prove removed.
  public mutating func discardRoute<Queue: GICv4PhysicalCommandQueue>(
    device: UInt32, event: UInt32,
    coordinator: inout GICv4DirectInjectionCoordinator<Queue>
  ) -> GICv4DirectRouteDiscardResult {
    guard let found = locate(device: device, event: event), found.occupied else { return .missing }
    guard records[found.index].state == GICv4DirectRouteState.direct.rawValue else {
      return .rejected
    }
    let evidenceWasLost = coordinator.completionEvidenceLost
    let discarded = coordinator.discardRoute(
      device: device, event: event, vpeID: records[found.index].vpeID)
    if discarded {
      remove(at: found.index)
      return .discarded
    }
    if !evidenceWasLost && coordinator.completionEvidenceLost {
      markQuarantined(at: found.index)
      return .quarantined
    }
    return .rejected
  }

  /// Forget every route after the machine owner has reset the physical ITS
  /// in a way that discarded all route mappings. `routesDiscarded` is the
  /// explicit evidence input, matching the coordinator's recovery boundary;
  /// without it software must retain quarantined keys rather than allowing
  /// reuse of keys silicon may still own. The caller remaps live assignments
  /// afterward from the guest ITS's authoritative translation state.
  @discardableResult public mutating func resetAfterPhysicalItsReset(
    routesDiscarded: Bool
  ) -> Bool {
    guard routesDiscarded else { return false }
    for index in records.indices {
      records[index] = Record()
      reverseOwners[index] = 0
    }
    routesInUse = 0
    quarantinedRoutes = 0
    return true
  }
}
