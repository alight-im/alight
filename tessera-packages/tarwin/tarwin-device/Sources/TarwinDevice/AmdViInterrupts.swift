/// AMD-Vi interrupt remapping (Tarwin §18.1 x64 row, §18.2 rule 3): a
/// device's interrupt request names a position in a table that belongs to
/// that device alone, never a vector or a CPU. `AmdViUnit.start` leaves
/// every device's interrupts aborted; a device raises only what its
/// attached table holds.

/// Structure memory that can also replace a whole 16-byte table entry in
/// one store.
public protocol AmdViInterruptMemory: AmdViMemory, ~Copyable {
  /// Store both little-endian words of the 16-byte aligned entry at
  /// `physical` as one atomic 16-byte store (`cmpxchg16b`), visible to the
  /// unit before return: the unit never reads one old and one new word.
  mutating func publishEntry(_ physical: UInt64, _ low: UInt64, _ high: UInt64) -> Bool
}

/// Where an entry sends the interrupt: a vector on one CPU, named by its
/// x2APIC identifier. Fixed delivery, physical destination, no redirection.
/// Edge or level is the sender's (an I/O APIC pin keeps its own trigger).
public struct AmdViInterruptTarget: Equatable, Sendable {
  public let vector: UInt8, destination: UInt32
  /// Vectors below 32 are the processor's exceptions.
  public init?(vector: UInt8, destination: UInt32) {
    guard vector >= 32 else { return nil }
    self.vector = vector
    self.destination = destination
  }
  var low: UInt64 { 1 | UInt64(destination & 0xff_ffff) << 8 }
  var high: UInt64 { UInt64(vector) | UInt64(destination >> 24) << 56 }
  /// Valid, faults reported, fixed, physical, not a guest's: every other
  /// bit clear.
  init?(low: UInt64, high: UInt64) {
    guard low & ~(0xff_ffff << 8) == 1, high & 0x00ff_ffff_ffff_ff00 == 0 else { return nil }
    self.init(
      vector: UInt8(truncatingIfNeeded: high),
      destination: UInt32((low >> 8) & 0xff_ffff) | UInt32(high >> 56) << 24)
  }
}

/// What a table position holds, read without changing anything.
public enum AmdViInterruptSlot: Equatable, Sendable {
  case vacant
  case live(AmdViInterruptTarget)
  /// Not valid, still owned: the unit may hold a cached copy until `retire`
  /// completes.
  case detached
  /// Outside the table, unreadable, or not an entry this code writes.
  case damaged
}

/// The message a device (or an I/O APIC pin, whose redirection entry carries
/// `data` as its vector) is programmed with to raise position `index`.
public struct AmdViInterruptMessage: Equatable, Sendable {
  public let address: UInt64, data: UInt32
}

extension AmdViCommand {
  /// Everything the unit cached of one device's interrupt table.
  static func interruptTable(_ id: UInt16) -> AmdViCommand {
    AmdViCommand(low: 5 << 60 | UInt64(id), high: 0)
  }
}

/// The interrupt table of one device-table index (a device, or the devices
/// firmware aliases to it). The caller serializes all use under the unit
/// lock and chooses the positions (a slot's fixed run of vector objects maps
/// onto a run of positions), so no operation here searches the table.
public struct AmdViInterruptTable {
  public let device: UInt16
  /// Positions in the table; indexes are below it.
  public let entries: UInt32
  /// The largest block one multiple-message MSI capability takes: its 32
  /// messages, or the table.
  public var maxBlock: UInt32 { min(entries, 32) }
  private let table: UInt64, binding: UInt64

  /// `table` is 2^indexBits entries of 16 bytes, physically contiguous and
  /// page aligned, owned by this structure until `detach` returns true; one
  /// page holds indexBits 8. A request's position is the low bits of its
  /// message data, of which the unit reads the next three as the kind of
  /// interrupt, so a table has at most 512 positions. The unit must remap
  /// to x2APIC destinations.
  public init?(device: UInt16, table: UInt64, indexBits: UInt8, unit: AmdViUnit) {
    guard unit.interruptRemapping, unit.valid(device), indexBits <= 9, AmdViUnit.page(table),
      table <= AmdViUnit.limit - ((UInt64(16) << indexBits) - 1)
    else { return nil }
    self.device = device
    self.table = table
    entries = UInt32(1) << indexBits
    // Interrupt control valid, the table's length and address, fixed and
    // arbitrated requests remapped; nothing else passes.
    binding = 1 | UInt64(indexBits) << 1 | table | 2 << 60
  }

  /// Give the device this table, every position vacant. The device's
  /// interrupts are blocked before this (the cold start, or `detach`), and
  /// the caller keeps them disabled at the device until this returns true.
  /// false after the table was written is uncertain: repeat the same call.
  /// The cost is the table's size.
  public func attach<M: AmdViInterruptMemory & ~Copyable, R: AmdViRegisters & ~Copyable>(
    unit: AmdViUnit, memory: inout M, registers: inout R
  ) -> Bool {
    guard let entry = unit.entry(device), let word = memory.word(entry + 16) else { return false }
    if word == AmdViUnit.interruptsBlocked {
      var at = table
      let end = table + UInt64(entries) * 16
      while at < end {
        guard memory.publish(at, 0) else { return false }
        at += 8
      }
      guard memory.publish(entry + 16, binding) else { return false }
    } else if word != binding {
      return false
    }
    return unit.execute(
      .device(device), .interruptTable(device), registers: &registers, memory: &memory)
  }

  /// Take the table from the device: its interrupts are aborted again. The
  /// caller has disabled interrupt generation at the device first. After
  /// true the table's memory is the caller's; false leaves the unit's
  /// cached copy uncertain, so the memory stays this table's and the same
  /// call is repeated.
  public func detach<M: AmdViInterruptMemory & ~Copyable, R: AmdViRegisters & ~Copyable>(
    interruptsDisabled: Bool, unit: AmdViUnit, memory: inout M, registers: inout R
  ) -> Bool {
    guard interruptsDisabled, let entry = unit.entry(device), let word = memory.word(entry + 16)
    else { return false }
    if word == binding {
      guard memory.publish(entry + 16, AmdViUnit.interruptsBlocked) else { return false }
    } else if word != AmdViUnit.interruptsBlocked {
      return false
    }
    return unit.execute(
      .device(device), .interruptTable(device), registers: &registers, memory: &memory)
  }

  private func entry(_ index: UInt32) -> UInt64? {
    index < entries ? table + UInt64(index) * 16 : nil
  }

  public func slot<M: AmdViInterruptMemory & ~Copyable>(_ index: UInt32, memory: inout M)
    -> AmdViInterruptSlot
  {
    guard let e = entry(index), let low = memory.word(e), let high = memory.word(e + 8) else {
      return .damaged
    }
    if low == 0 { return high == 0 ? .vacant : .detached }
    guard let target = AmdViInterruptTarget(low: low, high: high) else { return .damaged }
    return .live(target)
  }

  /// Fill a vacant position. The unit may have cached the position as
  /// absent, so the entry is in force only when this returns true; false
  /// with the entry written is uncertain, and installing again what the
  /// position already holds repeats the invalidation.
  public func install<M: AmdViInterruptMemory & ~Copyable, R: AmdViRegisters & ~Copyable>(
    index: UInt32, target: AmdViInterruptTarget, unit: AmdViUnit, memory: inout M,
    registers: inout R
  ) -> Bool {
    guard let e = entry(index), let low = memory.word(e), let high = memory.word(e + 8) else {
      return false
    }
    if low != target.low || high != target.high {
      guard low == 0, high == 0, memory.publishEntry(e, target.low, target.high) else {
        return false
      }
    }
    return unit.execute(.interruptTable(device), nil, registers: &registers, memory: &memory)
  }

  /// Move a live entry to another vector or CPU (the driver's threads
  /// moved). The entry changes in one store, so a request sees the old pair
  /// or the new one; requests may reach the old pair until this returns
  /// true. false leaves the new pair written and the unit's cached copy
  /// uncertain: repeat the same call.
  public func retarget<M: AmdViInterruptMemory & ~Copyable, R: AmdViRegisters & ~Copyable>(
    index: UInt32, target: AmdViInterruptTarget, unit: AmdViUnit, memory: inout M,
    registers: inout R
  ) -> Bool {
    guard let e = entry(index), let low = memory.word(e), let high = memory.word(e + 8),
      AmdViInterruptTarget(low: low, high: high) != nil
    else { return false }
    if low != target.low || high != target.high {
      guard memory.publishEntry(e, target.low, target.high) else { return false }
    }
    return unit.execute(.interruptTable(device), nil, registers: &registers, memory: &memory)
  }

  /// Take an entry out: stop new requests, drop the unit's cached copy,
  /// then make the position reusable. The caller has disabled the device's
  /// interrupt generation first. false keeps the position owned and not
  /// valid (quarantined); repeat the call. An interrupt the unit already
  /// forwarded may still be pending at its CPU when this returns: the
  /// caller's vector teardown waits that out. A vacant position answers
  /// true.
  public func retire<M: AmdViInterruptMemory & ~Copyable, R: AmdViRegisters & ~Copyable>(
    index: UInt32, unit: AmdViUnit, memory: inout M, registers: inout R
  ) -> Bool {
    guard let e = entry(index), let low = memory.word(e), let high = memory.word(e + 8) else {
      return false
    }
    if low == 0, high == 0 { return true }
    if low != 0 {
      // The vector stays behind as the mark of a position still owned.
      guard AmdViInterruptTarget(low: low, high: high) != nil,
        memory.publishEntry(e, 0, high & 0xff)
      else { return false }
    }
    guard unit.execute(.interruptTable(device), nil, registers: &registers, memory: &memory)
    else { return false }
    return memory.publishEntry(e, 0, 0)
  }

  /// The message that raises position `index`. A multiple-message MSI
  /// capability programmed with it replaces the low bits of the data with
  /// its message number, so it needs `count` consecutive positions, a
  /// power of two within `maxBlock`, starting at a multiple of `count`;
  /// MSI-X and I/O APIC pins take one position each.
  public func message(index: UInt32, count: UInt32 = 1) -> AmdViInterruptMessage? {
    guard count != 0, count & (count - 1) == 0, count <= maxBlock, index < entries,
      index & (count - 1) == 0
    else { return nil }
    return AmdViInterruptMessage(address: 0xfee0_0000, data: index)
  }
}
