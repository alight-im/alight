// Decode one RELR table. An even word selects an explicit 8-byte slot;
// an odd word selects a bitmap of the next 63 slots. Each accepted word
// exposes pending offsets one at a time, in order, without allocating.
// Callers still check every slot is in a relocatable non-code segment.
public struct RelativeCursor {
  public internal(set) var anchorSeen: Bool
  public internal(set) var nextBase: UInt64
  public internal(set) var bits: UInt64
  public internal(set) var at: UInt64
  public let imageSize: UInt64

  public mutating func accept(_ word: UInt64) -> Bool {
    if bits != 0 { return false }
    if (word & 1) == 0 {
      if (word & 7) != 0 || !imageContains(imageSize, word, 8) { return false }
      if anchorSeen && word < nextBase { return false }
      at = word
      bits = 1
      nextBase = word + 8
      anchorSeen = true
      return true
    }
    if !anchorSeen || nextBase > 0xffff_ffff_ffff_fe07 { return false }
    let selected = word >> 1
    // A final sparse bitmap may extend beyond the image in unset bits.
    if selected != 0 {
      var high = selected
      var extent: UInt64 = 8
      while high > 1 {
        high = high >> 1
        extent += 8
      }
      if !imageContains(imageSize, nextBase, extent) { return false }
    }
    at = nextBase
    bits = selected
    nextBase += 504
    return true
  }

  // Valid only while bits != 0. The sentinel cannot be an aligned slot.
  public mutating func take() -> UInt64 {
    if bits == 0 { return 0xffff_ffff_ffff_ffff }
    while (bits & 1) == 0 {
      bits = bits >> 1
      at += 8
    }
    let slot = at
    at += 8
    bits = bits >> 1
    return slot
  }

  public init(anchorSeen: Bool, nextBase: UInt64, bits: UInt64, at: UInt64, imageSize: UInt64) {
    self.anchorSeen = anchorSeen
    self.nextBase = nextBase
    self.bits = bits
    self.at = at
    self.imageSize = imageSize
  }
}

/// Apply a validated relative table to the exclusive, private memory image
/// starting at its load bias. `section` must be the same immutable TLD1 bytes
/// that produced `directory`, disjoint from `memory`. Whole-image validation
/// must already have checked destinations and cross-table overlaps. The first
/// pass checks every slot, original word and addition before any write; on
/// false the caller must discard the image.
public func applyRelativeRelocations(
  _ directory: LoaderDirectory, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, imageBase: UInt64
) -> Bool {
  let table = directory[.relative]
  guard table.bytes.lowerBound >= 0, table.bytes.upperBound <= section.count,
    table.bytes.count == Int(table.count) * 8,
    disjointRelocationInput(section, memory: memory)
  else { return false }
  let reader = ELFReader(bytes: section)
  func pass(_ write: Bool) -> Bool {
    var cursor = WireCursor(reader: reader, pos: table.bytes.lowerBound, end: table.bytes.upperBound)
    var relr = RelativeCursor(
      anchorSeen: false, nextBase: 0, bits: 0, at: 0, imageSize: UInt64(memory.count))
    while let h = cursor.take(8) {
      guard relr.accept(reader.u64(h)) else { return false }
      while relr.bits != 0 {
        let slot = relr.take()
        guard imageContains(UInt64(memory.count), slot, 8) else { return false }
        let at = Int(slot)
        let current = UInt64(littleEndian: memory.loadUnaligned(fromByteOffset: at, as: UInt64.self))
        guard current <= UInt64.max - imageBase else { return false }
        if write {
          let relocated = current + imageBase
          for byte in 0..<8 {
            memory[at + byte] = UInt8(truncatingIfNeeded: relocated >> UInt64(byte * 8))
          }
        }
      }
    }
    return cursor.pos == cursor.end
  }
  return pass(false) && pass(true)
}

/// Apply a validated plain authenticated relative table on x64 or RV64. Each valid
/// slot's original word is the target RVA; the stored result is that RVA plus
/// the load bias. AArch64 uses process-key signing instead and is refused for
/// nonempty tables here. `section` must be the immutable TLD1 bytes that
/// produced `directory`, disjoint from `memory`. Whole-image validation must
/// already have checked writable destinations and non-overlapping writes.
/// Validation and arithmetic complete before any write.
public func applyPlainAuthenticatedRelocations(
  _ directory: LoaderDirectory, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, imageBase: UInt64, machine: UInt16
) -> Bool {
  let table = directory[.authenticated]
  guard table.bytes.lowerBound >= 0, table.bytes.upperBound <= section.count,
    table.bytes.count == Int(table.count) * 12,
    machine == ElfMachine.x64 || machine == ElfMachine.rv64 || machine == ElfMachine.aarch64,
    machine != ElfMachine.aarch64 || table.count == 0,
    disjointRelocationInput(section, memory: memory)
  else { return false }
  let reader = ELFReader(bytes: section)
  func pass(_ write: Bool) -> Bool {
    var cursor = WireCursor(reader: reader, pos: table.bytes.lowerBound, end: table.bytes.upperBound)
    for _ in 0..<table.count {
      guard let h = cursor.take(8), let tag = cursor.take(4), WireCursor.functionTag(reader.u32(tag))
      else { return false }
      let slot = reader.u64(h)
      guard slot & 7 == 0, imageContains(UInt64(memory.count), slot, 8) else { return false }
      let at = Int(slot)
      let current = UInt64(littleEndian: memory.loadUnaligned(fromByteOffset: at, as: UInt64.self))
      guard current <= UInt64.max - imageBase else { return false }
      if write {
        let relocated = current + imageBase
        for byte in 0..<8 {
          memory[at + byte] = UInt8(truncatingIfNeeded: relocated >> UInt64(byte * 8))
        }
      }
    }
    return cursor.pos == cursor.end
  }
  return pass(false) && pass(true)
}
