// §28.5: the debugger's software breakpoints. A breakpoint is the
// architecture's break instruction written over the first bytes of an
// instruction, with the bytes it replaced kept here: the debugger reads and
// writes the kernel's memory as if no breakpoint were set, and the bytes go
// back when the breakpoint is cleared or the debugger leaves.
//
// The composition owns the memory and gives the two accessors every
// operation takes: a read and a write of one byte of kernel memory, the
// write able to change kernel code while every processor is stopped. The
// table is changed only then, by the one processor that serves the stub.
public struct DebugBreakpointTable: ~Copyable {
  /// Entries: sixteen bytes each, the address, the replaced bytes and their count.
  private let entries: UnsafeMutableRawPointer
  /// Open addressing over the address: an entry's place plus one, zero when free.
  private let index: UnsafeMutablePointer<UInt32>
  private let slots: UInt32
  public let capacity: UInt32
  public private(set) var count: UInt32 = 0
  public let architecture: DebugTargetArchitecture

  private static func slotCount(_ breakpoints: UInt32) -> UInt32 {
    var slots: UInt32 = 4
    while slots < breakpoints &* 2 { slots &*= 2 }
    return slots
  }

  /// The memory a table of `breakpoints` breakpoints needs, or nil for a
  /// count no table has.
  public static func regionBytes(breakpoints: UInt32) -> UInt64? {
    guard breakpoints >= 1, breakpoints <= 65536 else { return nil }
    return UInt64(breakpoints) * 16 + UInt64(slotCount(breakpoints)) * 4
  }

  /// `region` is eight-byte aligned, at least `regionBytes` long, and the
  /// table's alone for as long as the table exists.
  public init?(
    region: UnsafeMutableRawPointer, bytes: UInt64, breakpoints: UInt32,
    architecture: DebugTargetArchitecture
  ) {
    guard let needed = Self.regionBytes(breakpoints: breakpoints), bytes >= needed,
      UInt(bitPattern: region) & 7 == 0
    else { return nil }
    entries = region
    capacity = breakpoints
    slots = Self.slotCount(breakpoints)
    index = (region + Int(breakpoints) * 16).bindMemory(to: UInt32.self, capacity: Int(slots))
    index.initialize(repeating: 0, count: Int(slots))
    self.architecture = architecture
  }

  private func address(_ entry: UInt32) -> UInt64 {
    (entries + Int(entry) * 16).load(as: UInt64.self)
  }
  private func length(_ entry: UInt32) -> UInt64 {
    UInt64((entries + Int(entry) * 16 + 12).load(as: UInt8.self))
  }
  private func saved(_ entry: UInt32, _ offset: UInt64) -> UnsafeMutablePointer<UInt8> {
    (entries + Int(entry) * 16 + 8 + Int(offset)).assumingMemoryBound(to: UInt8.self)
  }

  private func home(_ address: UInt64) -> UInt32 {
    UInt32(truncatingIfNeeded: (address &* 0x9e37_79b9_7f4a_7c15) >> 32) & (slots - 1)
  }

  /// The index slot naming the breakpoint at `address`, or nil.
  private func slot(of address: UInt64) -> UInt32? {
    var slot = home(address)
    while true {
      let entry = index[Int(slot)]
      if entry == 0 { return nil }
      if self.address(entry - 1) == address { return slot }
      slot = (slot + 1) & (slots - 1)
    }
  }

  private func entry(at address: UInt64) -> UInt32? {
    guard let slot = slot(of: address) else { return nil }
    return index[Int(slot)] - 1
  }

  /// The breakpoint that covers `address` and which of its bytes that is.
  private func covering(_ address: UInt64) -> (entry: UInt32, offset: UInt64)? {
    var offset: UInt64 = 0
    while offset < 4, offset <= address {
      if let entry = entry(at: address - offset), length(entry) > offset {
        return (entry, offset)
      }
      offset += 1
    }
    return nil
  }

  /// Whether a breakpoint is set at exactly `address`.
  public func contains(_ address: UInt64) -> Bool { slot(of: address) != nil }

  /// Sets the breakpoint the debugger asked for with `Z0,address,kind`.
  /// True when it is set now, or already was with the same kind. False,
  /// with memory as it was, for a kind or an address the architecture has
  /// no break instruction for, a breakpoint over another's bytes, a full
  /// table, or memory that cannot be read and written.
  public mutating func set(
    address: UInt64, kind: UInt64, read: (UInt64) -> UInt8?, write: (UInt64, UInt8) -> Bool
  ) -> Bool {
    guard let instruction = architecture.breakInstruction(kind: kind, address: address),
      address <= UInt64.max - (instruction.length - 1)
    else { return false }
    if let present = entry(at: address) { return length(present) == instruction.length }
    var offset: UInt64 = 0
    while offset < instruction.length {
      if covering(address + offset) != nil { return false }
      offset += 1
    }
    guard count < capacity else { return false }
    let new = count
    offset = 0
    while offset < instruction.length {
      guard let byte = read(address + offset) else { return false }
      saved(new, offset).pointee = byte
      offset += 1
    }
    guard
      plant(
        address, instruction.word, instruction.length, original: { saved(new, $0).pointee },
        read: read, write: write)
    else { return false }
    (entries + Int(new) * 16).storeBytes(of: address, as: UInt64.self)
    (entries + Int(new) * 16 + 12).storeBytes(of: UInt8(instruction.length), as: UInt8.self)
    var slot = home(address)
    while index[Int(slot)] != 0 { slot = (slot + 1) & (slots - 1) }
    index[Int(slot)] = new + 1
    count += 1
    return true
  }

  /// Clears the breakpoint set with the same address and kind. False when
  /// there is none, or its bytes could not be written back; it stays set then.
  public mutating func clear(
    address: UInt64, kind: UInt64, write: (UInt64, UInt8) -> Bool
  ) -> Bool {
    guard let instruction = architecture.breakInstruction(kind: kind, address: address),
      let entry = entry(at: address), length(entry) == instruction.length,
      restore(entry, write: write)
    else { return false }
    remove(address)
    return true
  }

  /// Clears every breakpoint: what the composition does before the machine
  /// runs without a debugger. False when some bytes could not be written
  /// back; the table is empty either way.
  public mutating func clearAll(write: (UInt64, UInt8) -> Bool) -> Bool {
    var whole = true
    while count != 0 {
      let last = count - 1
      if !restore(last, write: write) { whole = false }
      remove(address(last))
    }
    return whole
  }

  /// The byte the kernel has at `address` when a breakpoint covers it: what
  /// a memory read answers there. Nil where no breakpoint is.
  public func originalByte(at address: UInt64) -> UInt8? {
    guard let found = covering(address) else { return nil }
    return saved(found.entry, found.offset).pointee
  }

  /// A debugger's write of `byte` to `address` under a breakpoint: the byte
  /// becomes what clearing the breakpoint writes back and the break
  /// instruction stays. False where no breakpoint is; the composition
  /// writes memory itself then.
  public mutating func storeOriginal(at address: UInt64, _ byte: UInt8) -> Bool {
    guard let found = covering(address) else { return false }
    saved(found.entry, found.offset).pointee = byte
    return true
  }

  /// One byte of kernel memory as the debugger is shown it.
  public func readByte(_ address: UInt64, memory: (UInt64) -> UInt8?) -> UInt8? {
    originalByte(at: address) ?? memory(address)
  }

  /// One byte of kernel memory written for the debugger.
  public mutating func writeByte(
    _ address: UInt64, _ byte: UInt8, memory: (UInt64, UInt8) -> Bool
  ) -> Bool {
    storeOriginal(at: address, byte) || memory(address, byte)
  }

  /// The address of the breakpoint a break-instruction trap came from, given
  /// the program counter the trap reported: where the processor continues
  /// once the breakpoint is cleared. Nil when the trap is not one of the
  /// debugger's breakpoints; it is the kernel's own then.
  public func trapped(programCounter: UInt64) -> UInt64? {
    // An x64 breakpoint trap reports the address after the one-byte instruction.
    let address = architecture == .x64 ? programCounter &- 1 : programCounter
    return contains(address) ? address : nil
  }

  private func restore(_ entry: UInt32, write: (UInt64, UInt8) -> Bool) -> Bool {
    let address = address(entry)
    var offset: UInt64 = 0
    var whole = true
    while offset < length(entry) {
      if !write(address + offset, saved(entry, offset).pointee) { whole = false }
      offset += 1
    }
    return whole
  }

  /// Takes the breakpoint at `address` out of the table: the last entry
  /// moves into its place, and the index closes the gap it leaves.
  private mutating func remove(_ address: UInt64) {
    guard var slot = slot(of: address) else { return }
    let entry = index[Int(slot)] - 1
    let last = count - 1
    if entry != last, let moved = self.slot(of: self.address(last)) {
      (entries + Int(entry) * 16).copyMemory(from: entries + Int(last) * 16, byteCount: 16)
      index[Int(moved)] = entry + 1
    }
    count = last
    index[Int(slot)] = 0
    var next = (slot + 1) & (slots - 1)
    while index[Int(next)] != 0 {
      let wanted = home(self.address(index[Int(next)] - 1))
      // The entry may move back into the gap unless its home lies after it.
      if (next &- wanted) & (slots - 1) >= (next &- slot) & (slots - 1) {
        index[Int(slot)] = index[Int(next)]
        index[Int(next)] = 0
        slot = next
      }
      next = (next + 1) & (slots - 1)
    }
  }
}

/// Writes a break instruction and reads it back; on any failure the bytes
/// that were there are written again.
func plant(
  _ address: UInt64, _ word: UInt32, _ length: UInt64, original: (UInt64) -> UInt8,
  read: (UInt64) -> UInt8?, write: (UInt64, UInt8) -> Bool
) -> Bool {
  var offset: UInt64 = 0
  var planted = true
  while offset < length {
    let byte = UInt8(truncatingIfNeeded: word >> (offset * 8))
    if !write(address + offset, byte) || read(address + offset) != byte {
      planted = false
      break
    }
    offset += 1
  }
  if planted { return true }
  var undo: UInt64 = 0
  while undo <= offset, undo < length {
    _ = write(address + undo, original(undo))
    undo += 1
  }
  return false
}

extension DebugTargetArchitecture {
  /// The break instruction a `Z0` packet of `kind` asks for at `address`:
  /// its bytes, first byte lowest, and how many. `kind` is the length of the
  /// instruction replaced: 4 on aarch64 (`brk #0`), 1 on x64 (`int3`), 2 or
  /// 4 on rv64 (`c.ebreak`, `ebreak`). Nil for another kind or an address
  /// no instruction starts at.
  public func breakInstruction(kind: UInt64, address: UInt64) -> (word: UInt32, length: UInt64)? {
    switch self {
    case .aarch64:
      return kind == 4 && address & 3 == 0 ? (0xd420_0000, 4) : nil
    case .x64:
      return kind == 1 ? (0xcc, 1) : nil
    case .rv64:
      guard address & 1 == 0 else { return nil }
      if kind == 2 { return (0x9002, 2) }
      return kind == 4 ? (0x0010_0073, 4) : nil
    }
  }
}
