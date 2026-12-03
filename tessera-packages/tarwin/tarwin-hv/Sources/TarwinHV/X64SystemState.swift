import TarwinSyscall

// §23.3 register set 3 on x64: the system state a VMM must set to start a
// vCPU in real, protected or long mode, and must read to snapshot one. The
// other architectures enter their guests through the program state alone;
// their system registers are reached through system-register exits.
//
// 24 words: CR0, CR3, CR4, EFER; GDTR base, GDTR limit, IDTR base, IDTR
// limit; then CS, DS, ES, FS, GS, SS, TR, LDTR as two words each: the
// descriptor word (selector in bits 0-15, attributes in 16-31 in VMCB form,
// limit in 32-63) and the base.
//
// Every combination the processor would refuse at entry is refused here, at
// the call, so `run` never fails on VMM-supplied state and nothing reaches
// the VMCB or VMCS unchecked. Bits the kernel owns (EFER.SVME, CR4.VMXE and
// SMXE) are not the guest's to set.

public struct X64SystemRegisters {
  public static let wordCount = 24
  public static let segmentCount = 8
  /// Indices into the segment block.
  public static let cs = 0, ss = 5, tr = 6, ldtr = 7

  /// CR4 bits a guest of this machine may set, derived from the features the
  /// machine was created with; `physicalBits` bounds CR3.
  public let cr4Allowed: UInt64
  public let physicalBits: UInt8
  private let words: UnsafeMutablePointer<UInt64>

  public init?(
    words: UnsafeMutablePointer<UInt64>, cr4Allowed: UInt64, physicalBits: UInt8
  ) {
    // VMXE (13) and SMXE (14) are never offered through this set.
    guard cr4Allowed & (1 << 13 | 1 << 14) == 0, cr4Allowed >> 32 == 0,
      physicalBits >= 32, physicalBits <= 52
    else { return nil }
    self.words = words
    self.cr4Allowed = cr4Allowed
    self.physicalBits = physicalBits
  }

  static func canonical(_ address: UInt64) -> Bool {
    let top = address >> 47
    return top == 0 || top == 0x1ffff
  }

  /// The architectural reset state: real mode at F000:FFF0's segment.
  public static func reset(into words: UnsafeMutableBufferPointer<UInt64>) {
    precondition(words.count == wordCount)
    for i in words.indices { words[i] = 0 }
    words[0] = 0x6000_0010  // CD, NW, ET
    words[5] = 0xffff
    words[7] = 0xffff
    func descriptor(_ selector: UInt64, _ attributes: UInt64) -> UInt64 {
      selector | attributes << 16 | 0xffff << 32
    }
    words[8] = descriptor(0xf000, 0x9b)
    words[9] = 0xffff_0000
    for segment in 1...5 { words[8 + segment * 2] = descriptor(0, 0x93) }
    words[8 + tr * 2] = descriptor(0, 0x8b)
    words[8 + ldtr * 2] = descriptor(0, 0x82)
  }

  public func valid(_ state: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard state.count == Self.wordCount else { return false }
    let cr0 = state[0], cr3 = state[1], cr4 = state[2], efer = state[3]
    let pe = cr0 & 1 != 0, pg = cr0 >> 31 & 1 != 0
    // CR0: upper half reserved; paging needs protection; NW without CD is
    // an invalid cache mode.
    guard cr0 >> 32 == 0, !pg || pe, cr0 >> 29 & 1 == 0 || cr0 >> 30 & 1 != 0 else {
      return false
    }
    guard cr4 & ~cr4Allowed == 0 else { return false }
    // EFER: SCE, LME, LMA and NXE only. LMA is exactly LME with paging,
    // and long mode needs PAE.
    let lme = efer >> 8 & 1 != 0, lma = efer >> 10 & 1 != 0
    guard efer & ~(1 | 1 << 8 | 1 << 10 | 1 << 11) == 0, lma == (lme && pg),
      !lma || cr4 >> 5 & 1 != 0
    else { return false }
    // CR3 must name guest-physical memory; PCID bits only with CR4.PCIDE.
    if lma {
      guard cr3 >> UInt64(physicalBits) == 0 else { return false }
      if cr4 >> 17 & 1 == 0 && cr3 & 0xfe7 != 0 { return false }
    } else {
      guard cr3 >> 32 == 0, cr4 >> 17 & 1 == 0 else { return false }
    }
    guard Self.canonical(state[4]), state[5] <= 0xffff, Self.canonical(state[6]),
      state[7] <= 0xffff
    else { return false }

    for segment in 0..<Self.segmentCount {
      let word = state[8 + segment * 2], base = state[9 + segment * 2]
      let attributes = word >> 16 & 0xffff
      let present = attributes >> 7 & 1 != 0
      // VMCB form: type 0-3, S 4, DPL 5-6, P 7, AVL 8, L 9, D/B 10, G 11.
      guard attributes >> 12 == 0 else { return false }
      if lma {
        guard Self.canonical(base) else { return false }
      } else {
        guard base >> 32 == 0 else { return false }
      }
      switch segment {
      case Self.cs:
        // Present code segment; 64-bit code is never also default-32.
        guard present, attributes & 0x18 == 0x18 else { return false }
        if attributes >> 9 & 1 != 0 {
          guard lma, attributes >> 10 & 1 == 0 else { return false }
        }
      case Self.tr:
        // A busy TSS: 16-bit only outside long mode.
        let type = attributes & 0x1f
        guard present, type == 0xb || (!lma && type == 3) else { return false }
      case Self.ldtr:
        if present { guard attributes & 0x1f == 2 else { return false } }
      default:
        // Data, or readable code, when usable.
        if present {
          guard attributes >> 4 & 1 != 0, attributes & 0xa != 0x8 else { return false }
        }
      }
    }
    // CPL lives in SS.DPL; real mode runs at 0, and CS.DPL matches for
    // non-conforming code.
    let ssDpl = state[8 + Self.ss * 2] >> 21 & 3
    let csAttributes = state[8] >> 16
    if !pe && ssDpl != 0 { return false }
    if pe && csAttributes & 4 == 0 && csAttributes >> 5 & 3 != ssDpl { return false }
    return true
  }

  /// The caller holds the vCPU's state lock, as for the integer set.
  public func transfer(
    _ call: UInt64, cpu: VirtualCpuState, words buffer: UnsafeMutableBufferPointer<UInt64>
  ) -> HvError {
    guard call == TarwinCall.virtualCpuGetRegisters || call == TarwinCall.virtualCpuSetRegisters,
      buffer.count == Self.wordCount
    else { return .invalid }
    guard !cpu.running else { return .busy }
    if call == TarwinCall.virtualCpuSetRegisters {
      guard valid(buffer) else { return .invalid }
      for i in buffer.indices { words[i] = buffer[i] }
    } else {
      for i in buffer.indices { buffer[i] = words[i] }
    }
    return .ok
  }
}
