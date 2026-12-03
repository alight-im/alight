// Translating a guest linear address through the guest's own page tables,
// for the one thing the kernel reads from guest memory on an exit: the bytes
// of the instruction that trapped (an MMIO access the hardware does not
// decode). The processor has just executed that instruction, so the walk
// checks presence, not permissions; a table that changed underneath yields
// nil and the exit is reported as an exception instead of being guessed.

public enum X64GuestPaging: Equatable, Sendable {
  case none
  /// 32-bit two-level paging; `pse` allows 4 MiB pages.
  case legacy(pse: Bool)
  /// Three-level PAE paging.
  case pae
  /// Four-level IA-32e paging.
  case long

  public init(cr0: UInt64, cr4: UInt64, efer: UInt64) {
    if cr0 >> 31 & 1 == 0 {
      self = .none
    } else if efer >> 10 & 1 != 0 {
      self = .long
    } else if cr4 >> 5 & 1 != 0 {
      self = .pae
    } else {
      self = .legacy(pse: cr4 >> 4 & 1 != 0)
    }
  }
}

/// The guest physical address `linear` maps to. `read` loads a little-endian
/// table entry of the given byte width at a guest physical address, nil where
/// the guest has no memory.
public func x64GuestTranslate(
  linear: UInt64, paging: X64GuestPaging, cr3: UInt64, read: (UInt64, Int) -> UInt64?
) -> UInt64? {
  let frame: UInt64 = 0x000f_ffff_ffff_f000
  switch paging {
  case .none:
    return linear
  case .legacy(let pse):
    guard linear >> 32 == 0,
      let directory = read(cr3 & 0xffff_f000 | (linear >> 22) << 2, 4), directory & 1 != 0
    else { return nil }
    if pse && directory & 0x80 != 0 {
      // Bits 13...20 of the entry are address bits 32...39.
      return (directory >> 13 & 0xff) << 32 | directory & 0xffc0_0000 | linear & 0x3f_ffff
    }
    guard let entry = read(directory & 0xffff_f000 | (linear >> 12 & 0x3ff) << 2, 4),
      entry & 1 != 0
    else { return nil }
    return entry & 0xffff_f000 | linear & 0xfff
  case .pae, .long:
    var table: UInt64
    var level: UInt64
    if paging == .pae {
      guard linear >> 32 == 0, let pointer = read(cr3 & 0xffff_ffe0 | (linear >> 30) << 3, 8),
        pointer & 1 != 0
      else { return nil }
      table = pointer & frame
      level = 2
    } else {
      let top = linear >> 47
      guard top == 0 || top == 0x1ffff else { return nil }
      table = cr3 & frame
      level = 4
    }
    while true {
      let shift = 12 + 9 * (level - 1)
      guard let entry = read(table | (linear >> shift & 0x1ff) << 3, 8), entry & 1 != 0 else {
        return nil
      }
      if level == 1 { return entry & frame | linear & 0xfff }
      if entry & 0x80 != 0 {
        // A 1 GiB page exists only at level 3, a 2 MiB page only at level 2.
        guard level <= 3 else { return nil }
        let mask = (1 as UInt64) << shift - 1
        return entry & frame & ~mask | linear & mask
      }
      table = entry & frame
      level -= 1
    }
  }
}
