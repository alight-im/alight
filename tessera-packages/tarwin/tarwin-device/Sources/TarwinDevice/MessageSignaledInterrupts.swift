// MSI and MSI-X capability inventory and vector-index allocation for
// DeviceSlot.allocateVectors (Tarwin.md section 19.2). This file owns the
// structural PCI rules that are independent of the interrupt controller:
// capability-list validation, MSI layout geometry, MSI-X table/PBA placement,
// and atomic selection of exact vector indices. The controller owner still
// supplies interrupt-remapping messages, routes them toward the driver's CPUs
// and performs the hardware table writes.

/// One memory BAR extent known from trusted enumeration. MSI-X table and
/// pending-bit-array offsets are relative to the base of the BAR named by the
/// capability. The base address is deliberately not part of this structural
/// inventory: only the kernel's unchanged resource record proves that the
/// extent is the same BAR the capability describes.
public struct PciBarExtent: Equatable, Sendable {
  public let index: UInt8
  public let bytes: UInt64

  public init?(index: UInt8, bytes: UInt64) {
    guard index < 6, bytes != 0 else { return nil }
    self.index = index
    self.bytes = bytes
  }
}

/// The memory BARs of one function, indexed by BAR number. A PCI function has
/// six BAR slots, so the inventory is a fixed value and a second extent for
/// an occupied slot is refused instead of shadowing the first.
public struct PciBarExtents: Sendable {
  private var slots = InlineArray<6, PciBarExtent?>(repeating: nil)

  public init() {}

  /// False, leaving the inventory unchanged, when the BAR is already present.
  public mutating func insert(_ bar: PciBarExtent) -> Bool {
    guard slots[Int(bar.index)] == nil else { return false }
    slots[Int(bar.index)] = bar
    return true
  }

  public subscript(index: UInt32) -> PciBarExtent? {
    index < 6 ? slots[Int(index)] : nil
  }
}

public enum MessageInterruptInventoryRejection: Error, Equatable, Sendable {
  /// A required configuration-space read failed or used an impossible shape.
  case malformedConfigurationRead
  /// The capability-list pointer chain is malformed, too deep or unterminated.
  case malformedCapabilityList
  case capabilityListCycle
  /// PCI permits at most one MSI capability and at most one MSI-X capability
  /// in a function. A duplicate is not ambiguously usable.
  case duplicateMsiCapability
  case duplicateMsiXCapability
  /// The MSI capability's declared layout crosses the end of the conventional
  /// 256-byte capability space, sets a reserved control bit, or uses a
  /// reserved multiple-message exponent.
  case malformedMsiCapability
  /// The MSI-X capability is truncated or sets reserved control bits.
  case malformedMsiXCapability
  /// The trusted BAR inventory itself is malformed or duplicated.
  case invalidBarInventory
  /// The MSI-X table or pending-bit array names a reserved/missing BAR,
  /// extends beyond its BAR, or overlaps the other structure in the same BAR.
  case invalidMsiXLocation
}

/// The invariant geometry of an MSI capability. Message contents are not
/// interpreted here; interrupt-remapping owns them. `capableVectorCount` is
/// the hardware-advertised power-of-two multiple-message count (1...32).
public struct MsiCapability: Equatable, Sendable {
  public let offset: UInt32
  public let capableVectorCount: UInt16
  public let uses64BitAddress: Bool
  public let perVectorMasking: Bool
  public let maskOffset: UInt32?
  public let pendingOffset: UInt32?

  public init(
    offset: UInt32, capableVectorCount: UInt16, uses64BitAddress: Bool,
    perVectorMasking: Bool, maskOffset: UInt32?, pendingOffset: UInt32?
  ) {
    self.offset = offset
    self.capableVectorCount = capableVectorCount
    self.uses64BitAddress = uses64BitAddress
    self.perVectorMasking = perVectorMasking
    self.maskOffset = maskOffset
    self.pendingOffset = pendingOffset
  }

  /// MSI multiple-message allocation is exact: hardware can allocate only a
  /// nonzero power of two no larger than the capable count. Unlike MSI-X,
  /// there is no sparse vector-index set for the kernel to choose.
  public func supportsExactAllocation(count: UInt16) -> Bool {
    count != 0 && count <= capableVectorCount && count & (count - 1) == 0
  }
}

/// Placement of one MSI-X in-BAR structure. `offset` is relative to the BAR
/// base and is eight-byte aligned by the encoding's low three BIR bits.
public struct MsiXBarStructure: Equatable, Sendable {
  public let barIndex: UInt8
  public let offset: UInt64
  public let bytes: UInt64

  public init(barIndex: UInt8, offset: UInt64, bytes: UInt64) {
    self.barIndex = barIndex
    self.offset = offset
    self.bytes = bytes
  }
}

/// The invariant geometry of an MSI-X capability. `tableSize` is the decoded
/// number of table entries (1...2,048), never the encoded size-minus-one.
public struct MsiXCapability: Equatable, Sendable {
  public let offset: UInt32
  public let tableSize: UInt16
  public let table: MsiXBarStructure
  public let pendingBits: MsiXBarStructure

  public init(
    offset: UInt32, tableSize: UInt16, table: MsiXBarStructure,
    pendingBits: MsiXBarStructure
  ) {
    self.offset = offset
    self.tableSize = tableSize
    self.table = table
    self.pendingBits = pendingBits
  }

  /// BAR-relative byte offset of one table entry, or nil when the vector or
  /// the publicly supplied capability geometry is inconsistent. Inventory
  /// parsing already proves these relations; recomputing them here keeps a
  /// hand-constructed capability from turning arithmetic into another table.
  public func tableEntryOffset(_ vector: UInt16) -> UInt64? {
    guard tableSize != 0, tableSize <= 2048, vector < tableSize,
      table.barIndex < 6, table.offset & 7 == 0,
      table.bytes >= UInt64(tableSize) * 16
    else { return nil }
    let relative = UInt64(vector) * 16
    guard relative <= table.bytes, 16 <= table.bytes - relative else { return nil }
    let (offset, overflow) = table.offset.addingReportingOverflow(relative)
    return overflow ? nil : offset
  }
}

/// The message-signaled interrupt capabilities of one PCI function. Neither
/// capability being present is a valid device shape, not a parse failure.
public struct MessageSignaledInterruptInventory: Equatable, Sendable {
  public let msi: MsiCapability?
  public let msix: MsiXCapability?

  public init(msi: MsiCapability?, msix: MsiXCapability?) {
    self.msi = msi
    self.msix = msix
  }

  private static func configRead(
    _ read: (UInt32, UInt32) -> UInt32?, _ offset: UInt32, _ width: UInt32
  ) -> UInt32? {
    guard width == 1 || width == 2 || width == 4,
      width == 1 || offset % width == 0,
      UInt64(offset) + UInt64(width) <= 4096
    else { return nil }
    return read(offset, width)
  }

  private static func placement(
    raw: UInt32, bytes: UInt64, bars: PciBarExtents
  ) -> MsiXBarStructure? {
    let bir = raw & 7
    guard let bar = bars[bir] else { return nil }
    let offset = UInt64(raw & 0xffff_fff8)
    guard offset <= bar.bytes, bytes <= bar.bytes - offset else { return nil }
    return MsiXBarStructure(barIndex: UInt8(bir), offset: offset, bytes: bytes)
  }

  private static func overlaps(
    _ firstOffset: UInt64, _ firstBytes: UInt64,
    _ secondOffset: UInt64, _ secondBytes: UInt64
  ) -> Bool {
    // Both extents were already proven inside their BARs, so these additions
    // cannot overflow.
    firstOffset < secondOffset + secondBytes && secondOffset < firstOffset + firstBytes
  }

  private static func parseMsi(
    at offset: UInt32, read: (UInt32, UInt32) -> UInt32?
  ) -> Result<MsiCapability, MessageInterruptInventoryRejection> {
    guard let control = configRead(read, offset + 2, 2) else {
      return .failure(.malformedConfigurationRead)
    }
    let exponent = (control >> 1) & 7
    // Bits 15...9 are reserved in the MSI message-control register. Bit 8
    // is per-vector-masking capability; bits below it include both static
    // capability and dynamic enable/count state and are not inventoried here.
    guard exponent <= 5, control & 0xfe00 == 0 else {
      return .failure(.malformedMsiCapability)
    }
    let wide = control & 0x80 != 0
    let masking = control & 0x100 != 0
    let dataOffset = wide ? offset + 12 : offset + 8
    var end = dataOffset + 2
    var maskOffset: UInt32?
    var pendingOffset: UInt32?
    if masking {
      maskOffset = wide ? offset + 16 : offset + 12
      pendingOffset = wide ? offset + 20 : offset + 16
      end = (pendingOffset ?? end) + 4
    }
    guard end <= 0x100 else { return .failure(.malformedMsiCapability) }
    // The fields whose layout was decoded must themselves be readable. Their
    // values belong to the controller owner; this inventory only proves the
    // capability cannot change shape underneath later validation.
    guard configRead(read, offset + 4, 4) != nil, configRead(read, dataOffset, 2) != nil else {
      return .failure(.malformedConfigurationRead)
    }
    if wide, configRead(read, offset + 8, 4) == nil {
      return .failure(.malformedConfigurationRead)
    }
    if let maskOffset, configRead(read, maskOffset, 4) == nil {
      return .failure(.malformedConfigurationRead)
    }
    if let pendingOffset, configRead(read, pendingOffset, 4) == nil {
      return .failure(.malformedConfigurationRead)
    }
    return .success(
      MsiCapability(
        offset: offset, capableVectorCount: UInt16(1 << exponent),
        uses64BitAddress: wide, perVectorMasking: masking,
        maskOffset: maskOffset, pendingOffset: pendingOffset))
  }

  private static func parseMsiX(
    at offset: UInt32, read: (UInt32, UInt32) -> UInt32?, bars: PciBarExtents
  ) -> Result<MsiXCapability, MessageInterruptInventoryRejection> {
    guard offset <= 0x100 - 12,
      let control = configRead(read, offset + 2, 2),
      let tableRaw = configRead(read, offset + 4, 4),
      let pendingRaw = configRead(read, offset + 8, 4)
    else { return .failure(.malformedConfigurationRead) }
    // Bits 13...11 are reserved in the MSI-X message-control register;
    // bits 15 and 14 are the dynamic enable/function-mask state, and the
    // low eleven bits encode table size minus one.
    guard control & 0x3800 == 0 else { return .failure(.malformedMsiXCapability) }
    let tableSize = UInt16((control & 0x7ff) + 1)
    let tableBytes = UInt64(tableSize) * 16
    let pendingBytes = UInt64((UInt32(tableSize) + 63) / 64) * 8
    guard let table = placement(raw: tableRaw, bytes: tableBytes, bars: bars),
      let pending = placement(raw: pendingRaw, bytes: pendingBytes, bars: bars)
    else { return .failure(.invalidMsiXLocation) }
    if table.barIndex == pending.barIndex,
      overlaps(table.offset, table.bytes, pending.offset, pending.bytes)
    {
      return .failure(.invalidMsiXLocation)
    }
    return .success(
      MsiXCapability(
        offset: offset, tableSize: tableSize, table: table, pendingBits: pending))
  }

  /// Inspect the conventional PCI capability list. `read` is a mediated,
  /// naturally aligned little-endian configuration read of width 1, 2 or 4.
  /// `bars` is trusted enumeration state, not driver-reported BAR contents.
  /// Unknown capabilities are ignored; malformed MSI/MSI-X claims fail closed
  /// because vector allocation would otherwise use geometry the kernel cannot
  /// prove.
  public static func inspect(
    read: (UInt32, UInt32) -> UInt32?, bars: PciBarExtents
  ) -> Result<MessageSignaledInterruptInventory, MessageInterruptInventoryRejection> {
    guard let status = configRead(read, 0x06, 2) else {
      return .failure(.malformedConfigurationRead)
    }
    if status & 0x10 == 0 {
      return .success(MessageSignaledInterruptInventory(msi: nil, msix: nil))
    }
    guard let first = configRead(read, 0x34, 1), first != 0 else {
      return .failure(.malformedCapabilityList)
    }
    var pointer = UInt32(first)
    // One bit per four-byte-aligned capability offset in the 256-byte space.
    var visited: UInt64 = 0
    var msi: MsiCapability?
    var msix: MsiXCapability?
    var depth = 0
    while pointer != 0 {
      guard depth < 64 else { return .failure(.malformedCapabilityList) }
      depth += 1
      guard pointer >= 0x40, pointer <= 0xfe, pointer & 3 == 0 else {
        return .failure(.malformedCapabilityList)
      }
      let bit: UInt64 = 1 << UInt64(pointer >> 2)
      guard visited & bit == 0 else { return .failure(.capabilityListCycle) }
      visited |= bit
      guard let id = configRead(read, pointer, 1),
        let next = configRead(read, pointer + 1, 1)
      else { return .failure(.malformedConfigurationRead) }
      if id == 0xff { return .failure(.malformedCapabilityList) }
      if id == 0x05 {
        guard msi == nil else { return .failure(.duplicateMsiCapability) }
        switch parseMsi(at: pointer, read: read) {
        case .success(let capability): msi = capability
        case .failure(let rejection): return .failure(rejection)
        }
      } else if id == 0x11 {
        guard msix == nil else { return .failure(.duplicateMsiXCapability) }
        switch parseMsiX(at: pointer, read: read, bars: bars) {
        case .success(let capability): msix = capability
        case .failure(let rejection): return .failure(rejection)
        }
      }
      pointer = UInt32(next)
    }
    return .success(MessageSignaledInterruptInventory(msi: msi, msix: msix))
  }
}

/// Atomic owner of MSI-X table indices for one live device/epoch. Selection
/// is lowest-free and sparse: MSI-X does not require contiguity, and exact
/// atomic batches are more important than preserving a contiguous order that
/// hardware does not define. A failed allocation or retirement validates the
/// whole batch before changing any index, so partial publication is impossible.
///
/// Ownership is one bit per table entry in a fixed 2,048-bit map: the
/// allocator is a plain value with no storage of its own to fail or leak.
public struct MsiXVectorAllocator: Equatable, Sendable {
  public let tableSize: UInt16
  private var allocated = InlineArray<32, UInt64>(repeating: 0)
  private var allocatedCount: UInt16 = 0

  public init?(tableSize: UInt16) {
    guard tableSize != 0, tableSize <= 2048 else { return nil }
    self.tableSize = tableSize
  }

  public static func == (left: MsiXVectorAllocator, right: MsiXVectorAllocator) -> Bool {
    guard left.tableSize == right.tableSize, left.allocatedCount == right.allocatedCount else {
      return false
    }
    for word in 0..<32 where left.allocated[word] != right.allocated[word] { return false }
    return true
  }

  public func isAllocated(_ vector: UInt16) -> Bool {
    vector < tableSize && allocated[Int(vector >> 6)] & (1 << UInt64(vector & 63)) != 0
  }

  public var freeCount: UInt16 {
    tableSize - allocatedCount
  }

  /// Allocate exactly `chosen.count` distinct indices or none. Indices are
  /// written in ascending numeric order, which is also the order in which
  /// the table writer programs them.
  public mutating func allocate(into chosen: UnsafeMutableBufferPointer<UInt16>) -> Bool {
    guard chosen.count != 0, chosen.count <= Int(freeCount) else { return false }
    var filled = 0
    var word = 0
    while filled < chosen.count {
      // `freeCount` proved enough clear bits exist below `tableSize`; bits at
      // and above it are never set, and the search stops before reaching one.
      var free = ~allocated[word]
      while free != 0, filled < chosen.count {
        let bit = free.trailingZeroBitCount
        chosen[filled] = UInt16(word * 64 + bit)
        filled += 1
        free &= free - 1
        allocated[word] |= 1 << UInt64(bit)
      }
      word += 1
    }
    allocatedCount += UInt16(chosen.count)
    return true
  }

  /// Retire exactly one allocated batch. The batch is validated as a whole
  /// before any index becomes reusable; duplicate, unknown or foreign indices
  /// leave the allocation untouched.
  public mutating func retire(_ vectors: UnsafeBufferPointer<UInt16>) -> Bool {
    guard vectors.count != 0, vectors.count <= Int(allocatedCount) else { return false }
    var batch = InlineArray<32, UInt64>(repeating: 0)
    for index in 0..<vectors.count {
      let vector = vectors[index]
      let word = Int(vector >> 6), bit: UInt64 = 1 << UInt64(vector & 63)
      guard isAllocated(vector), batch[word] & bit == 0 else { return false }
      batch[word] |= bit
    }
    for word in 0..<32 { allocated[word] &= ~batch[word] }
    allocatedCount -= UInt16(vectors.count)
    return true
  }
}

/// The message-signaled mechanism selected for one device lease. MSI and
/// MSI-X are never mixed on one lease: existing vectors must keep their exact
/// meaning while later batches are added, and the architecture does not give
/// the kernel a safe serialized way to change a live function from one
/// mechanism to the other.
public enum PciMessageInterruptMechanism: Equatable, Sendable {
  case msi
  case msix
}

/// The controller owner's deterministic mechanism policy. Preferring MSI-X is
/// the usual PCI policy because it carries non-power-of-two counts, sparse
/// table indices and up to 2,048 vectors. The fallback is considered only
/// before the first live vector exists; once a mechanism is selected it is
/// locked until every vector of the lease generation using it has retired.
public enum PciMessageInterruptMechanismPreference: Equatable, Sendable {
  case preferMsiX
  case preferMsi
  case msiXOnly
  case msiOnly
}

public enum PciMessageVectorAllocationRefusal: Error, Equatable, Sendable {
  /// The policy has no present capability it may use at all.
  case noUsableCapability
  /// The requested count or ordinal range can never be represented, even in
  /// a completely unused capability.
  case unsupportedCount
  /// `firstOrdinal + count` crosses the architecture's 2,048-entry vector
  /// ordinal space.
  case invalidOrdinalRange
  /// An ordinal in the batch is already live. The caller's ordinal stream is
  /// kernel-owned, so this is malformed composition evidence, not exhaustion.
  case ordinalInUse
  /// The output storage does not exactly match the requested batch.
  case outputMismatch
  /// The selected mechanism is structurally able to carry the count but its
  /// remaining table/vector state cannot carry this batch now.
  case exhausted
}

public enum PciMessageVectorRetirementRejection: Error, Equatable, Sendable {
  case invalidOrdinalRange
  case outputMismatch
  case unknownOrdinal
  /// The ordinal map, mechanism or MSI-X index owner disagree. Such state is
  /// never partially repaired by retirement.
  case inconsistentVectorOwnership
}

/// The live binding of one kernel interrupt ordinal to the function-local
/// MSI/MSI-X vector index that hardware programming and activation must use.
/// Ordinals are dense in allocation order for the kernel; vector indices are
/// hardware table positions and need not equal them after a failed batch is
/// retired and later indices are reused.
public struct PciMessageVectorBinding: Equatable, Sendable {
  public let ordinal: UInt16
  public let vector: UInt16
  public let mechanism: PciMessageInterruptMechanism

  public init(ordinal: UInt16, vector: UInt16, mechanism: PciMessageInterruptMechanism) {
    self.ordinal = ordinal
    self.vector = vector
    self.mechanism = mechanism
  }
}

/// Packed ordinal-to-vector ownership for the architecture's 2,048 vector
/// ordinals. Each vector index needs eleven bits, so the complete arbitrary
/// map is exactly 352 words plus 32-word liveness and batch-boundary bitmaps.
/// This is constant storage and constant-time lookup; activation never scans
/// the MSI-X table.
private struct PciVectorOrdinalMap: Equatable, Sendable {
  private var values = InlineArray<352, UInt64>(repeating: 0)
  private var live = InlineArray<32, UInt64>(repeating: 0)
  private var batchStarts = InlineArray<32, UInt64>(repeating: 0)
  private var batchEnds = InlineArray<32, UInt64>(repeating: 0)

  init() {}

  static func == (left: PciVectorOrdinalMap, right: PciVectorOrdinalMap) -> Bool {
    for word in 0..<352 where left.values[word] != right.values[word] { return false }
    for word in 0..<32
    where left.live[word] != right.live[word]
      || left.batchStarts[word] != right.batchStarts[word]
      || left.batchEnds[word] != right.batchEnds[word]
    { return false }
    return true
  }

  private func bit(_ bitmap: borrowing InlineArray<32, UInt64>, _ ordinal: UInt16) -> Bool {
    bitmap[Int(ordinal >> 6)] & (UInt64(1) << UInt64(ordinal & 63)) != 0
  }

  private static func setBit(
    _ bitmap: inout InlineArray<32, UInt64>, _ ordinal: UInt16, _ value: Bool
  ) {
    let bit = UInt64(1) << UInt64(ordinal & 63)
    if value {
      bitmap[Int(ordinal >> 6)] |= bit
    } else {
      bitmap[Int(ordinal >> 6)] &= ~bit
    }
  }

  func isLive(_ ordinal: UInt16) -> Bool {
    guard ordinal < 2048 else { return false }
    return live[Int(ordinal >> 6)] & (UInt64(1) << UInt64(ordinal & 63)) != 0
  }

  func isExactBatch(firstOrdinal: UInt32, count: UInt16) -> Bool {
    guard count != 0, UInt64(firstOrdinal) + UInt64(count) <= 2048 else { return false }
    let first = UInt16(firstOrdinal)
    let last = UInt16(firstOrdinal + UInt32(count - 1))
    guard bit(batchStarts, first), bit(batchEnds, last) else { return false }
    for offset in 0..<Int(count) {
      let ordinal = UInt16(firstOrdinal + UInt32(offset))
      if ordinal != first, bit(batchStarts, ordinal) { return false }
      if ordinal != last, bit(batchEnds, ordinal) { return false }
    }
    return true
  }

  mutating func markBatch(firstOrdinal: UInt32, count: UInt16) {
    let first = UInt16(firstOrdinal)
    let last = UInt16(firstOrdinal + UInt32(count - 1))
    Self.setBit(&batchStarts, first, true)
    Self.setBit(&batchEnds, last, true)
  }

  mutating func clearBatch(firstOrdinal: UInt32, count: UInt16) {
    let first = UInt16(firstOrdinal)
    let last = UInt16(firstOrdinal + UInt32(count - 1))
    Self.setBit(&batchStarts, first, false)
    Self.setBit(&batchEnds, last, false)
  }

  private func packedVector(at ordinal: UInt16) -> UInt16 {
    let bit = Int(ordinal) * 11
    let word = bit >> 6
    let shift = bit & 63
    var value = (values[word] >> shift) & 0x7ff
    if shift > 53 {
      let lowBits = 64 - shift
      let highBits = 11 - lowBits
      value |= (values[word + 1] & ((UInt64(1) << highBits) - 1)) << lowBits
    }
    return UInt16(value)
  }

  private mutating func writeVector(_ vector: UInt16, at ordinal: UInt16) {
    let bit = Int(ordinal) * 11
    let word = bit >> 6
    let shift = bit & 63
    // Shift an eleven-bit mask only while every bit remains in the first
    // word. At a boundary the overflowing mask would collapse to zero, so
    // the low and high parts are masked separately.
    let lowBits = min(11, 64 - shift)
    let lowMask = ((UInt64(1) << lowBits) - 1) << shift
    values[word] &= ~lowMask
    values[word] |= (UInt64(vector) & ((UInt64(1) << lowBits) - 1)) << shift
    if lowBits < 11 {
      let highBits = 11 - lowBits
      let highMask = (UInt64(1) << highBits) - 1
      values[word + 1] &= ~highMask
      values[word + 1] |= UInt64(vector) >> lowBits
    }
  }

  mutating func insert(ordinal: UInt16, vector: UInt16) -> Bool {
    guard ordinal < 2048, vector < 2048, !isLive(ordinal) else { return false }
    writeVector(vector, at: ordinal)
    live[Int(ordinal >> 6)] |= UInt64(1) << UInt64(ordinal & 63)
    return true
  }

  mutating func clear(ordinal: UInt16) -> Bool {
    guard ordinal < 2048, isLive(ordinal) else { return false }
    live[Int(ordinal >> 6)] &= ~(UInt64(1) << UInt64(ordinal & 63))
    writeVector(0, at: ordinal)
    return true
  }

  func vector(for ordinal: UInt16) -> UInt16? {
    guard isLive(ordinal) else { return nil }
    return packedVector(at: ordinal)
  }
}

/// Per-lease owner of message-signaled vector geometry. The inventory proves
/// the immutable capability shape; this value owns the live mechanism choice,
/// MSI's function-wide allocation, MSI-X's sparse table indices and the exact
/// ordinal-to-vector map used by later activation and retirement. Selection,
/// failure and retirement are atomic: a refused operation changes no index,
/// ordinal or mechanism state.
public struct PciMessageVectorAllocator: Equatable, Sendable {
  public let inventory: MessageSignaledInterruptInventory
  public let preference: PciMessageInterruptMechanismPreference
  public private(set) var activeMechanism: PciMessageInterruptMechanism?
  private var msiAllocatedCount: UInt16 = 0
  private var msixAllocator: MsiXVectorAllocator?
  private var ordinals = PciVectorOrdinalMap()
  private var liveVectorCount: UInt16 = 0

  public init(
    inventory: MessageSignaledInterruptInventory,
    preference: PciMessageInterruptMechanismPreference = .preferMsiX
  ) {
    self.inventory = inventory
    self.preference = preference
    if let msix = inventory.msix {
      msixAllocator = MsiXVectorAllocator(tableSize: msix.tableSize)
    }
  }

  public static func == (left: PciMessageVectorAllocator, right: PciMessageVectorAllocator)
    -> Bool
  {
    left.inventory == right.inventory && left.preference == right.preference
      && left.activeMechanism == right.activeMechanism
      && left.msiAllocatedCount == right.msiAllocatedCount
      && left.msixAllocator == right.msixAllocator
      && left.ordinals == right.ordinals
      && left.liveVectorCount == right.liveVectorCount
  }

  /// How many ordinals currently have live vector bindings.
  public var liveCount: UInt16 { liveVectorCount }

  private func allows(_ mechanism: PciMessageInterruptMechanism) -> Bool {
    switch (preference, mechanism) {
    case (.preferMsiX, _), (.preferMsi, _), (.msiXOnly, .msix), (.msiOnly, .msi):
      return true
    default:
      return false
    }
  }

  private func mechanismOrder()
    -> (PciMessageInterruptMechanism, PciMessageInterruptMechanism?)
  {
    switch preference {
    case .preferMsiX: return (.msix, .msi)
    case .preferMsi: return (.msi, .msix)
    case .msiXOnly: return (.msix, nil)
    case .msiOnly: return (.msi, nil)
    }
  }

  private func structurallySupports(
    _ mechanism: PciMessageInterruptMechanism, count: UInt16
  ) -> Bool {
    switch mechanism {
    case .msi:
      inventory.msi?.supportsExactAllocation(count: count) ?? false
    case .msix:
      inventory.msix.map { count <= $0.tableSize } ?? false
    }
  }

  private func presentlySupports(
    _ mechanism: PciMessageInterruptMechanism, count: UInt16
  ) -> Bool {
    guard structurallySupports(mechanism, count: count) else { return false }
    switch mechanism {
    case .msi:
      return msiAllocatedCount == 0
    case .msix:
      guard let msixAllocator else { return false }
      return count <= msixAllocator.freeCount
    }
  }

  private func candidate(for count: UInt16) -> PciMessageInterruptMechanism? {
    let (first, second) = mechanismOrder()
    if allows(first), presentlySupports(first, count: count) { return first }
    if let second, allows(second), presentlySupports(second, count: count) { return second }
    return nil
  }

  private func selectionRefusal(for count: UInt16) -> PciMessageVectorAllocationRefusal {
    let usable = (allows(.msi) && inventory.msi != nil)
      || (allows(.msix) && inventory.msix != nil)
    guard usable else { return .noUsableCapability }
    let representable = (allows(.msi) && structurallySupports(.msi, count: count))
      || (allows(.msix) && structurallySupports(.msix, count: count))
    return representable ? .exhausted : .unsupportedCount
  }

  /// Allocate exactly `count` vectors beginning at kernel ordinal
  /// `firstOrdinal`, writing their function-local vector indices in ordinal
  /// order. `vectors.count` must be exactly `count`; the caller owns that
  /// storage. A failure writes no ownership state. When the batch is later
  /// released or retired, `retire` uses the same ordinal range and recovers
  /// these hardware indices rather than assuming they equal the ordinals.
  public mutating func allocate(
    firstOrdinal: UInt32, count: UInt16,
    into vectors: UnsafeMutableBufferPointer<UInt16>
  ) -> Result<PciMessageInterruptMechanism, PciMessageVectorAllocationRefusal> {
    guard count != 0, count <= 2048 else { return .failure(.unsupportedCount) }
    guard vectors.count == Int(count) else { return .failure(.outputMismatch) }
    guard UInt64(firstOrdinal) + UInt64(count) <= 2048 else {
      return .failure(.invalidOrdinalRange)
    }
    for index in 0..<Int(count) {
      let ordinal = UInt16(firstOrdinal + UInt32(index))
      guard !ordinals.isLive(ordinal) else { return .failure(.ordinalInUse) }
    }

    let mechanism: PciMessageInterruptMechanism
    if let activeMechanism {
      mechanism = activeMechanism
      guard structurallySupports(mechanism, count: count) else {
        return .failure(.unsupportedCount)
      }
      guard presentlySupports(mechanism, count: count) else { return .failure(.exhausted) }
    } else {
      guard let selected = candidate(for: count) else {
        return .failure(selectionRefusal(for: count))
      }
      mechanism = selected
    }

    switch mechanism {
    case .msi:
      for index in 0..<Int(count) { vectors[index] = UInt16(index) }
    case .msix:
      guard var owner = msixAllocator else { return .failure(.exhausted) }
      let allocated = owner.allocate(into: vectors)
      guard allocated else { return .failure(.exhausted) }
      msixAllocator = owner
    }
    for index in 0..<Int(count) {
      let ordinal = UInt16(firstOrdinal + UInt32(index))
      // The whole range was validated before any vector index or ordinal was
      // consumed, so insertion cannot fail here.
      let inserted = ordinals.insert(ordinal: ordinal, vector: vectors[index])
      precondition(inserted)
    }
    ordinals.markBatch(firstOrdinal: firstOrdinal, count: count)
    liveVectorCount += count
    activeMechanism = mechanism
    if mechanism == .msi { msiAllocatedCount = count }
    return .success(mechanism)
  }

  /// Retire the exact allocation batch beginning at `firstOrdinal`, writing
  /// the hardware vector indices it owned in ordinal order. The batch is
  /// validated as a whole before any MSI-X index or ordinal becomes reusable.
  /// When it is the last live batch the mechanism lock is released too: this
  /// is the failed-publication path, while lease teardown destroys the whole
  /// allocator rather than reusing its epoch.
  public mutating func retire(
    firstOrdinal: UInt32, count: UInt16,
    into vectors: UnsafeMutableBufferPointer<UInt16>
  ) -> Result<PciMessageInterruptMechanism, PciMessageVectorRetirementRejection> {
    guard count != 0, count <= 2048, UInt64(firstOrdinal) + UInt64(count) <= 2048 else {
      return .failure(.invalidOrdinalRange)
    }
    guard vectors.count == Int(count) else { return .failure(.outputMismatch) }
    guard let mechanism = activeMechanism else { return .failure(.unknownOrdinal) }
    for index in 0..<Int(count) {
      let ordinal = UInt16(firstOrdinal + UInt32(index))
      guard ordinals.vector(for: ordinal) != nil else { return .failure(.unknownOrdinal) }
    }
    guard ordinals.isExactBatch(firstOrdinal: firstOrdinal, count: count) else {
      return .failure(.inconsistentVectorOwnership)
    }
    if mechanism == .msi {
      guard count == msiAllocatedCount else { return .failure(.inconsistentVectorOwnership) }
      for index in 0..<Int(count) {
        let ordinal = UInt16(firstOrdinal + UInt32(index))
        guard ordinals.vector(for: ordinal) == UInt16(index) else {
          return .failure(.inconsistentVectorOwnership)
        }
      }
    }
    for index in 0..<Int(count) {
      let ordinal = UInt16(firstOrdinal + UInt32(index))
      vectors[index] = ordinals.vector(for: ordinal) ?? 0
    }
    if mechanism == .msix {
      guard var owner = msixAllocator else { return .failure(.inconsistentVectorOwnership) }
      let retired = owner.retire(UnsafeBufferPointer(rebasing: vectors[0..<Int(count)]))
      guard retired else { return .failure(.inconsistentVectorOwnership) }
      msixAllocator = owner
    }
    for index in 0..<Int(count) {
      let ordinal = UInt16(firstOrdinal + UInt32(index))
      let cleared = ordinals.clear(ordinal: ordinal)
      precondition(cleared)
    }
    ordinals.clearBatch(firstOrdinal: firstOrdinal, count: count)
    liveVectorCount -= count
    if mechanism == .msi { msiAllocatedCount = 0 }
    if liveVectorCount == 0 { activeMechanism = nil }
    return .success(mechanism)
  }

  /// The live vector binding activation must program or unmask for one kernel
  /// ordinal, or nil when the ordinal is outside the architecture or has no
  /// live vector. This is the constant-time reverse of allocation's sparse
  /// MSI-X index ownership.
  public func binding(ordinal: UInt32) -> PciMessageVectorBinding? {
    guard ordinal < 2048, let mechanism = activeMechanism else { return nil }
    let narrow = UInt16(ordinal)
    guard let vector = ordinals.vector(for: narrow) else { return nil }
    return PciMessageVectorBinding(ordinal: narrow, vector: vector, mechanism: mechanism)
  }
}

#if !hasFeature(Embedded)
  // Hosted conveniences for tools and tests; each calls the fixed-storage
  // entry point above.
  extension MessageSignaledInterruptInventory {
    public static func inspect(
      read: (UInt32, UInt32) -> UInt32?, bars: [PciBarExtent]
    ) -> Result<MessageSignaledInterruptInventory, MessageInterruptInventoryRejection> {
      var extents = PciBarExtents()
      for bar in bars where !extents.insert(bar) { return .failure(.invalidBarInventory) }
      return inspect(read: read, bars: extents)
    }
  }
  extension MsiXVectorAllocator {
    public mutating func allocate(count: UInt16) -> [UInt16]? {
      guard count != 0 else { return nil }
      var chosen = [UInt16](repeating: 0, count: Int(count))
      return chosen.withUnsafeMutableBufferPointer({ allocate(into: $0) }) ? chosen : nil
    }
    public mutating func retire(_ vectors: [UInt16]) -> Bool {
      vectors.withUnsafeBufferPointer { retire($0) }
    }
  }
#endif
