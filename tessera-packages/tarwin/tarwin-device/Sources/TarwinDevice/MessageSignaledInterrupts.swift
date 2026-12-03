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
