/// VT-d interrupt remapping (Tarwin §18.1 x64 row, §18.2 rule 3): with it
/// enabled a device's interrupt request names an entry of a table the kernel
/// owns, never a vector or a CPU, and the entry is honoured only for the
/// requester it was installed for.

/// Who may raise an interrupt through an entry. There is no unverified form.
public enum VtdInterruptSource: Equatable, Sendable {
  /// Exactly this requester: a PCI function, or the source identifier
  /// firmware's DMAR scope gives an I/O APIC or an HPET block.
  case requester(UInt16)
  /// Any requester on buses `first...last`: functions behind a PCI Express
  /// to PCI bridge, whose requests carry the bridge's secondary bus.
  case buses(first: UInt8, last: UInt8)

  var word: UInt64? {
    switch self {
    case .requester(let id): return UInt64(id) | 1 << 18
    case .buses(let first, let last):
      guard first <= last else { return nil }
      return UInt64(first) << 8 | UInt64(last) | 2 << 18
    }
  }
}

/// Where an entry sends the interrupt: a vector on one CPU, named by its
/// x2APIC identifier. Fixed delivery, physical destination, no redirection.
public struct VtdInterruptTarget: Equatable, Sendable {
  public let vector: UInt8, destination: UInt32, levelTriggered: Bool
  /// Vectors below 32 are the processor's exceptions.
  public init?(vector: UInt8, destination: UInt32, levelTriggered: Bool = false) {
    guard vector >= 32 else { return nil }
    self.vector = vector
    self.destination = destination
    self.levelTriggered = levelTriggered
  }
  var word: UInt64 {
    1 | (levelTriggered ? 1 << 4 : 0) | UInt64(vector) << 16 | UInt64(destination) << 32
  }
}

/// What a table position holds, read without changing anything.
public enum VtdInterruptSlot: Equatable, Sendable {
  case vacant
  case live(VtdInterruptTarget)
  /// Not present, still owned: the unit may hold a cached copy until
  /// `retire` completes.
  case detached
  /// Outside the table, unreadable, or not an entry this code writes.
  case damaged
}

/// The message a device (or an I/O APIC pin, through the architecture's
/// remappable redirection entry) is programmed with to raise entry `index`.
public struct VtdInterruptMessage: Equatable, Sendable {
  public let address: UInt64, data: UInt32
}

extension VtdDescriptor {
  static let allInterruptEntries = VtdDescriptor(low: 4, high: 0)
  static func interruptEntry(_ index: UInt16) -> VtdDescriptor {
    VtdDescriptor(low: 4 | 1 << 4 | UInt64(index) << 32, high: 0)
  }
}

extension VtdFault {
  /// The table index of a blocked interrupt request, or nil for a blocked
  /// DMA request. A blocked interrupt of a bound requester is the device
  /// raising what it was not given (TARWIN-D0003).
  public var interruptIndex: UInt16? {
    (0x20...0x26).contains(reason) ? UInt16(truncatingIfNeeded: address >> 48) : nil
  }
}

/// The interrupt-remapping table of one VT-d unit. The caller serializes all
/// use under the unit lock and chooses the indexes (a slot's fixed run of
/// vector objects maps onto a run of indexes), so no operation here searches
/// the table.
public struct VtdInterruptRemapping {
  /// Entries in the table; indexes are below it.
  public let entries: UInt32
  /// The largest block of consecutive entries one multiple-message MSI
  /// capability takes: the 32 messages of the capability, or the table.
  public var maxBlock: UInt32 { min(entries, 32) }
  private let table: UInt64, sizeField: UInt64
  private enum Reg {
    static let extended: UInt32 = 0x10, command: UInt32 = 0x18, state: UInt32 = 0x1c
    static let table: UInt32 = 0xb8
  }
  private enum Bit {
    static let queue: UInt32 = 1 << 26
    static let remapping: UInt32 = 1 << 25, setTable: UInt32 = 1 << 24
    static let compatibility: UInt32 = 1 << 23
    /// The command bits that are requests, not states: a command is the
    /// current state without them plus the one being asked.
    static let oneShot: UInt32 = 1 << 30 | 1 << 29 | 1 << 27 | 1 << 24
  }

  /// `table` is 2^indexBits entries of 16 bytes, physically contiguous and
  /// page aligned, owned by this structure from here on; one page holds
  /// indexBits 8. The unit must remap interrupts for x2APIC destinations.
  public init?<R: VtdRegisters & ~Copyable>(
    registerBytes: UInt32, table: UInt64, indexBits: UInt8, unit: VtdScalableUnit,
    registers r: inout R
  ) {
    guard registerBytes >= 0xc0, (1...16).contains(indexBits) else { return nil }
    let ecap = r.read64(Reg.extended)
    let bytes = UInt64(16) << indexBits
    let maximum = (UInt64(1) << unit.physicalBits) - 1
    guard ecap != .max, ecap & (1 << 3) != 0, ecap & (1 << 4) != 0, ecap & 2 != 0,
      table != 0, table & 4095 == 0, table <= maximum, bytes - 1 <= maximum - table
    else { return nil }
    self.table = table
    entries = UInt32(1) << indexBits
    sizeField = UInt64(indexBits - 1)
  }

  private func state<R: VtdRegisters & ~Copyable>(_ bit: UInt32, set: Bool, _ r: inout R) -> Bool {
    while true {
      let value = r.read32(Reg.state)
      if value == .max { return false }
      if (value & bit != 0) == set { return true }
      if r.expired() { return false }
    }
  }

  /// Cold start, after `VtdScalableUnit.start` and before any device may
  /// raise an interrupt: never a takeover of a table firmware left enabled.
  /// Every entry is cleared, so every interrupt request is blocked until an
  /// entry is installed; requests in the compatibility format stay blocked
  /// for good. The cost is the table's size. On failure keep every
  /// requester's interrupts disabled.
  public func start<R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable>(
    unit: VtdScalableUnit, registers r: inout R, memory: inout M
  ) -> Bool {
    let before = r.read32(Reg.state)
    guard before != .max, before & Bit.queue != 0,
      before & (Bit.remapping | Bit.compatibility) == 0
    else { return false }
    var at = table
    let end = table + UInt64(entries) * 16
    while at < end {
      guard memory.publish(at, 0) else { return false }
      at += 8
    }
    let pointer = table | 1 << 11 | sizeField
    r.write64(Reg.table, pointer)
    guard r.read64(Reg.table) == pointer else { return false }
    let held = before & ~Bit.oneShot
    r.write32(Reg.command, held | Bit.setTable)
    guard state(Bit.setTable, set: true, &r),
      unit.execute(.allInterruptEntries, nil, registers: &r, memory: &memory)
    else { return false }
    r.write32(Reg.command, held | Bit.remapping)
    return state(Bit.remapping, set: true, &r) && r.read32(Reg.state) & Bit.compatibility == 0
  }

  private func entry(_ index: UInt32) -> UInt64? {
    index < entries ? table + UInt64(index) * 16 : nil
  }
  private static func target(_ low: UInt64) -> VtdInterruptTarget? {
    // Present, fixed delivery to a physical destination, remapped format,
    // faults reported: every other bit clear.
    guard low & 0xff00_ffef == 1 else { return nil }
    return VtdInterruptTarget(
      vector: UInt8(truncatingIfNeeded: low >> 16), destination: UInt32(low >> 32),
      levelTriggered: low & 16 != 0)
  }

  public func slot<M: VtdTableMemory & ~Copyable>(_ index: UInt32, memory: inout M)
    -> VtdInterruptSlot
  {
    guard let e = entry(index), let low = memory.word(e), let high = memory.word(e + 8) else {
      return .damaged
    }
    if low == 0 { return high == 0 ? .vacant : .detached }
    guard high != 0, let target = Self.target(low) else { return .damaged }
    return .live(target)
  }

  /// Give a vacant position to `source`. The unit caches no absent entry,
  /// so the entry is in force when this returns. Installing again what the
  /// position already holds succeeds and changes nothing.
  public func install<M: VtdTableMemory & ~Copyable>(
    index: UInt32, source: VtdInterruptSource, target: VtdInterruptTarget, memory: inout M
  ) -> Bool {
    guard let e = entry(index), let owner = source.word, let low = memory.word(e),
      let high = memory.word(e + 8)
    else { return false }
    if low == target.word, high == owner { return true }
    guard low == 0, high == 0 else { return false }
    // The source check is in place before the entry is present.
    return memory.publish(e + 8, owner) && memory.publish(e, target.word)
  }

  /// Move a live entry of `source` to another vector or CPU (the driver's
  /// threads moved). The vector and the destination are one word, so a
  /// request sees the old pair or the new one; requests may reach the old
  /// pair until this returns true. false leaves the new pair written and
  /// the unit's cached copy uncertain: repeat the same call.
  public func retarget<M: VtdTableMemory & ~Copyable, R: VtdRegisters & ~Copyable>(
    index: UInt32, source: VtdInterruptSource, target: VtdInterruptTarget, unit: VtdScalableUnit,
    memory: inout M, registers: inout R
  ) -> Bool {
    guard let e = entry(index), let owner = source.word, memory.word(e + 8) == owner,
      let low = memory.word(e), Self.target(low) != nil
    else { return false }
    if low != target.word { guard memory.publish(e, target.word) else { return false } }
    return unit.execute(
      .interruptEntry(UInt16(truncatingIfNeeded: index)), nil, registers: &registers,
      memory: &memory)
  }

  /// Take an entry of `source` out: stop new requests, drop the unit's
  /// cached copy, then make the position reusable. The caller has disabled
  /// the device's interrupt generation first. false keeps the position
  /// owned and not present (quarantined); repeat the call. An interrupt
  /// the unit already forwarded may still be pending at its CPU when this
  /// returns: the caller's vector teardown waits that out. A vacant
  /// position answers true.
  public func retire<M: VtdTableMemory & ~Copyable, R: VtdRegisters & ~Copyable>(
    index: UInt32, source: VtdInterruptSource, unit: VtdScalableUnit, memory: inout M,
    registers: inout R
  ) -> Bool {
    guard let e = entry(index), let owner = source.word, let low = memory.word(e),
      let high = memory.word(e + 8)
    else { return false }
    if low == 0, high == 0 { return true }
    guard high == owner else { return false }
    if low != 0 { guard memory.publish(e, 0) else { return false } }
    guard
      unit.execute(
        .interruptEntry(UInt16(truncatingIfNeeded: index)), nil, registers: &registers,
        memory: &memory)
    else { return false }
    return memory.publish(e + 8, 0)
  }

  /// The message that raises entry `index`. A multiple-message MSI
  /// capability programmed with it raises `index + n` for its message n, so
  /// it needs `count` consecutive entries, a power of two within
  /// `maxBlock`; MSI-X and I/O APIC pins take one entry each.
  public func message(index: UInt32, count: UInt32 = 1) -> VtdInterruptMessage? {
    guard count != 0, count & (count - 1) == 0, count <= maxBlock, index < entries,
      count <= entries - index
    else { return nil }
    // Remappable format with a subhandle: the device adds its message
    // number to data bits it finds zero.
    let address: UInt64 =
      0xfee0_0000 | UInt64(index & 0x7fff) << 5 | 1 << 4 | 1 << 3 | UInt64(index >> 15) << 2
    return VtdInterruptMessage(address: address, data: 0)
  }
}
