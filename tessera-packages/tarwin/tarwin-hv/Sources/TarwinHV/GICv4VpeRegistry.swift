// §23.4 machine-wide vPE ownership for GICv4.1 direct injection.
//
// The physical ITS command layer deliberately treats vPE identifiers,
// default doorbell LPIs and execution CPUs as separate inputs. A machine
// cannot treat the first two that way: two live vPEs with the same vPE
// identifier would share one hardware scheduling object, and two live vPEs
// with the same default doorbell would make a physical wake interrupt
// ambiguous. This registry is the allocation and reverse-lookup boundary that
// keeps those identities unique for the whole machine.
//
// A registry slot is a machine-owned direct-injection identity, not a guest's
// vCPU index within any one VM and not a physical CPU number. The machine
// composition binds a slot to one vCPU object for the slot's lifetime. If
// creation fails because the machine-sized slot or doorbell resources are
// full, that vCPU simply has no vPE and its assigned-device interrupts use
// the always-present software-injection lane. Doorbell interrupts reverse to
// a slot in constant time through a dense machine-owned physical-LPI window.
// Unused reverse-table entries form the doorbell free list, so doorbell
// allocation, release and reverse lookup are constant-time. Creation scans
// only the hardware-width vPE identifier bitmap; it never allocates memory or
// walks guest interrupt state.

/// The machine-wide owner of GICv4.1 vPE identifiers and default doorbells.
/// The caller supplies pinned machine memory in `init`; the registry does not
/// own or free that memory. All mutation is expected on the machine's
/// serialized hypervisor lane, and copies of this value must not be used to
/// create a second serialized owner of the same storage.
public struct GICv4VpeRegistry {
  private static let noDoorbellLink = UInt32.max
  private static let allocatedDoorbell = UInt32(1) << 31
  private static let firstLpi = 0x2000
  private static let lastLpi = 0x00ff_ffff
  private static let lpiCount = lastLpi - firstLpi + 1
  private static let vpeSlotLimit = 1 << 16

  public let slotCount: Int
  public let doorbellBase: UInt32
  public let doorbellCount: Int
  public private(set) var identifiers: GICv4VpeIDs
  public private(set) var doorbellsInUse = 0
  private let vpeSlots: UnsafeMutableBufferPointer<GICv4Vpe>
  private let occupiedWords: UnsafeMutableBufferPointer<UInt64>
  private let doorbellOwners: UnsafeMutableBufferPointer<UInt32>
  private var freeDoorbellHead: UInt32 = 0

  private static func aligned(_ value: Int, _ alignment: Int) -> Int {
    (value + alignment - 1) & ~(alignment - 1)
  }

  private static func wordCount(_ bits: Int) -> Int { (bits + 63) / 64 }

  /// Alignment the caller-pinned storage base must have. The layout's first
  /// and subsequent records are aligned inside the buffer relative to that
  /// base, so size alone is not sufficient admission evidence.
  public static var storageAlignment: Int {
    max(
      MemoryLayout<GICv4Vpe>.alignment, MemoryLayout<UInt64>.alignment,
      MemoryLayout<UInt32>.alignment)
  }

  /// Bytes of pinned storage required for a registry with these machine
  /// bounds. The layout is internal; callers use this size rather than
  /// predicting the order or alignment of the typed records.
  public static func storageBytes(slotCount: Int, doorbellCount: Int) -> Int? {
    guard slotCount > 0 && slotCount <= vpeSlotLimit,
      doorbellCount > 0 && doorbellCount <= lpiCount
    else { return nil }
    var total = 0
    total = aligned(total, MemoryLayout<GICv4Vpe>.alignment)
    total += MemoryLayout<GICv4Vpe>.stride * slotCount
    total = aligned(total, MemoryLayout<UInt64>.alignment)
    total += MemoryLayout<UInt64>.stride * wordCount(slotCount)
    total = aligned(total, MemoryLayout<UInt32>.alignment)
    total += MemoryLayout<UInt32>.stride * doorbellCount
    return total
  }

  /// Create a registry in the prefix of pinned `storage`. The memory must be
  /// machine memory unused by any other object; construction initializes the
  /// whole prefix described by `storageBytes`. `doorbellCount` may be smaller
  /// than `slotCount` when the machine owner deliberately bounds concurrent
  /// direct-injection vPEs; creation then fails closed at that resource
  /// boundary. The whole dense window must remain inside the architectural
  /// twenty-four-bit LPI space and the caller must choose it from LPIs the
  /// physical interrupt hardware actually implements for the machine owner.
  @unsafe public init?(
    storage: UnsafeMutableRawBufferPointer, capabilities: GICv4Capabilities,
    slotCount: Int, doorbellBase: UInt32, doorbellCount: Int
  ) {
    guard storage.baseAddress != nil,
      UInt(bitPattern: storage.baseAddress) & UInt(Self.storageAlignment - 1) == 0,
      slotCount > 0 && slotCount <= Int(capabilities.vpeLimit),
      doorbellCount > 0 && doorbellCount <= Self.lpiCount,
      doorbellBase >= UInt32(Self.firstLpi),
      UInt64(doorbellBase) + UInt64(doorbellCount - 1) <= UInt32(Self.lastLpi),
      let required = Self.storageBytes(slotCount: slotCount, doorbellCount: doorbellCount),
      storage.count >= required
    else { return nil }
    self.slotCount = slotCount
    self.doorbellBase = doorbellBase
    self.doorbellCount = doorbellCount
    identifiers = GICv4VpeIDs(capabilities: capabilities)

    var offset = 0
    func table<Record>(_ type: Record.Type, _ count: Int) -> UnsafeMutableBufferPointer<Record> {
      let base = unsafe storage.baseAddress.unsafelyUnwrapped
      let alignedOffset = Self.aligned(offset, MemoryLayout<Record>.alignment)
      let start = unsafe base.advanced(by: alignedOffset)
      offset = alignedOffset + MemoryLayout<Record>.stride * count
      return unsafe UnsafeMutableBufferPointer(
        start: start.bindMemory(to: Record.self, capacity: count), count: count)
    }
    vpeSlots = table(GICv4Vpe.self, slotCount)
    occupiedWords = table(UInt64.self, Self.wordCount(slotCount))
    doorbellOwners = table(UInt32.self, doorbellCount)
    unsafe vpeSlots.initialize(repeating: GICv4Vpe(id: 0, doorbell: UInt32(Self.firstLpi)))
    unsafe occupiedWords.initialize(repeating: 0)
    unsafe doorbellOwners.initialize(repeating: Self.noDoorbellLink)
    for offset in 0..<doorbellCount {
      doorbellOwners[offset] = offset + 1 < doorbellCount ? UInt32(offset + 1) : Self.noDoorbellLink
    }
  }

  private func validSlot(_ slot: Int) -> Bool { slot >= 0 && slot < slotCount }

  private func occupied(_ slot: Int) -> Bool {
    (occupiedWords[slot / 64] & (UInt64(1) << UInt64(slot & 63))) != 0
  }

  private mutating func allocateDoorbell(owner: UInt32) -> Int? {
    guard doorbellsInUse < doorbellCount, freeDoorbellHead != Self.noDoorbellLink
    else { return nil }
    let offset = Int(freeDoorbellHead)
    let next = doorbellOwners[offset]
    // Unallocated entries form the free list. Their links are dense offsets
    // below the architectural LPI count; allocated entries instead carry the
    // high owner tag, so corruption of one state into the other is never
    // silently consumed as a valid allocation.
    guard next == Self.noDoorbellLink
      || ((next & Self.allocatedDoorbell) == 0 && Int(next) < doorbellCount)
    else { return nil }
    doorbellOwners[offset] = Self.allocatedDoorbell | owner
    freeDoorbellHead = next
    doorbellsInUse += 1
    return offset
  }

  /// Create the still-unmapped vPE owned by `slot`. The returned value is a
  /// snapshot of the stored object; the registry remains the authority.
  /// Creation is atomic with respect to both identifiers: if either resource
  /// is exhausted no identifier or doorbell is consumed.
  public mutating func createVpe(slot: Int) -> GICv4Vpe? {
    guard validSlot(slot), !occupied(slot) else { return nil }
    guard let identifier = identifiers.allocate() else { return nil }
    guard let doorbellOffset = allocateDoorbell(owner: UInt32(slot)) else {
      _ = identifiers.release(identifier)
      return nil
    }
    let doorbell = doorbellBase + UInt32(doorbellOffset)
    vpeSlots[slot] = GICv4Vpe(id: identifier, doorbell: doorbell)
    occupiedWords[slot / 64] |= UInt64(1) << UInt64(slot & 63)
    return vpeSlots[slot]
  }

  /// A snapshot of the vPE owned by `slot`, or nil when that slot has no vPE.
  /// Mutating the copy does not mutate the registry; use `withVpe` or one of
  /// the physical-coordinator wrappers for state transitions.
  public func vpe(slot: Int) -> GICv4Vpe? {
    guard validSlot(slot), occupied(slot) else { return nil }
    return vpeSlots[slot]
  }

  /// Mutate the stored vPE in place under the caller's serialized machine
  /// lane. This is the handoff used by the run path, which must pass the live
  /// object to `ArmGuestCpu.run` rather than an unsynchronized copy.
  public mutating func withVpe<Result>(
    slot: Int, _ body: (inout GICv4Vpe) -> Result
  ) -> Result? {
    guard validSlot(slot), occupied(slot) else { return nil }
    return body(&vpeSlots[slot])
  }

  /// Release a still-unmapped vPE slot. A mapped, parked or resident vPE is
  /// refused because physical VMAPP invalidation must complete before either
  /// identifier can be reused. Successful release makes both the identifier
  /// and its dense doorbell available to a later creation without aliasing a
  /// live hardware object.
  public mutating func releaseVpe(slot: Int) -> Bool {
    guard validSlot(slot), occupied(slot),
      vpeSlots[slot].residency == .unmapped
    else { return false }
    let vpe = vpeSlots[slot]
    guard vpe.doorbell >= doorbellBase else { return false }
    let wideOffset = vpe.doorbell - doorbellBase
    guard wideOffset < UInt32(doorbellCount) else { return false }
    let offset = Int(wideOffset)
    let slotBit = UInt64(1) << UInt64(slot & 63)
    // Prove both resources before clearing either. Releasing only one would
    // let a later creation alias hardware state this slot still appears to
    // own; refusing a corrupt registry keeps that machine lane fail-closed.
    guard identifiers.isAllocated(vpe.id),
      doorbellOwners[offset] == Self.allocatedDoorbell | UInt32(slot)
    else { return false }
    _ = identifiers.release(vpe.id)
    doorbellOwners[offset] = freeDoorbellHead
    freeDoorbellHead = UInt32(offset)
    doorbellsInUse -= 1
    occupiedWords[slot / 64] &= ~slotBit
    vpeSlots[slot] = GICv4Vpe(id: 0, doorbell: UInt32(Self.firstLpi))
    return true
  }

  /// Reverse a physical default-doorbell interrupt to its owning machine slot
  /// and record the doorbell in that vPE. Nil means the interrupt is outside
  /// the machine-owned dense window or names a currently unallocated
  /// doorbell. `wake` is exactly `GICv4Vpe.doorbellFired`: true only when a
  /// parked vPE now has pending-while-parked evidence that makes its vCPU
  /// runnable. A resident vPE does not need a wake and a created but still
  /// unmapped vPE cannot have architectural pending state.
  public mutating func fireDoorbell(_ intid: UInt32) -> (slot: Int, wake: Bool)? {
    guard intid >= doorbellBase else { return nil }
    let wideOffset = intid - doorbellBase
    guard wideOffset < UInt32(doorbellCount) else { return nil }
    let offset = Int(wideOffset)
    let owner = doorbellOwners[offset]
    guard owner & Self.allocatedDoorbell != 0 else { return nil }
    let slot = Int(owner & ~Self.allocatedDoorbell)
    guard validSlot(slot), occupied(slot),
      vpeSlots[slot].doorbell == intid
    else { return nil }
    return (slot, vpeSlots[slot].doorbellFired())
  }

  /// Issue and synchronize VMAPP for a created vPE through the physical-ITS
  /// coordinator, committing the stored state only through the coordinator's
  /// already transactional operation. `physicalCpu` is the execution CPU whose
  /// redistributor first owns the vPE; it is deliberately independent of the
  /// machine slot the doorbell reverse lookup reports.
  public mutating func mapVpe<Queue: GICv4PhysicalCommandQueue>(
    slot: Int, physicalCpu: UInt32, coordinator: inout GICv4DirectInjectionCoordinator<Queue>,
    redistributor: UInt64, pendingTable: UInt64, configurationTable: UInt64,
    tableBits: UInt8, pendingTableZeroed: Bool
  ) -> Bool {
    guard validSlot(slot), occupied(slot) else { return false }
    return coordinator.mapVpe(
      &vpeSlots[slot], cpu: physicalCpu, redistributor: redistributor,
      pendingTable: pendingTable, configurationTable: configurationTable,
      tableBits: tableBits, pendingTableZeroed: pendingTableZeroed)
  }

  /// Unmap the parked vPE owned by `slot` after the coordinator completes the
  /// invalidating VMAPP and VSYNC. The slot remains allocated afterward: its
  /// identifier and doorbell are released only by `releaseVpe`.
  public mutating func unmapVpe<Queue: GICv4PhysicalCommandQueue>(
    slot: Int, coordinator: inout GICv4DirectInjectionCoordinator<Queue>, last: Bool = true
  ) -> Bool {
    guard validSlot(slot), occupied(slot) else { return false }
    return coordinator.unmapVpe(&vpeSlots[slot], last: last)
  }
}
