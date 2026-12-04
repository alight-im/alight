// §27.4 native-code hardening evidence at the probe entry. The compile service
// still owns code generation; this check is the small exact contract its output
// must satisfy before a control-flow artifact may be paired with machine code.
// A probe entry is an indirect kernel hook target, so the first instruction is
// the target architecture's forward-edge landing pad. x64 variable-length entry
// points need no alignment; the fixed-width AArch64 and RV64 entries do.
public func probeEntryLandingPadValid(
  architecture: ProbeArchitecture,
  codeBytes: UInt64,
  entryOffset: UInt64,
  byte: (UInt64) -> UInt8
) -> Bool {
  guard entryOffset <= codeBytes, UInt64(4) <= codeBytes - entryOffset else { return false }

  switch architecture {
  case .x64:
    // ENDBR64: F3 0F 1E FA. x64 IBT does not require the byte address of
    // this instruction to satisfy a fixed-width instruction alignment.
    return byte(entryOffset) == 0xf3 && byte(entryOffset + 1) == 0x0f
      && byte(entryOffset + 2) == 0x1e && byte(entryOffset + 3) == 0xfa

  case .aarch64:
    guard entryOffset & 3 == 0 else { return false }
    var word: UInt64 = 0
    var index: UInt64 = 0
    while index < 4 {
      word |= UInt64(byte(entryOffset + index)) << (index * 8)
      index += 1
    }
    // BTI c is the explicit call-compatible landing pad. PACIASP/PACIBSP are
    // also architecturally compatible landing pads and are what the compiler
    // emits first when return-address signing is live on a non-leaf entry.
    return word == 0xd503_245f || word == 0xd503_233f || word == 0xd503_237f

  case .rv64:
    // The code model has the C extension: instructions need only even
    // alignment, and the compiler places the LPAD at the entry wherever the
    // entry lies (PR-053).
    guard entryOffset & 1 == 0 else { return false }
    var word: UInt64 = 0
    var index: UInt64 = 0
    while index < 4 {
      word |= UInt64(byte(entryOffset + index)) << (index * 8)
      index += 1
    }
    // Zicfilp LPAD with Tarwin's exported-kernel-entry label zero. In the
    // architecture encoding this is AUIPC x0,0: bits 11...7 are zero and the
    // low opcode bits are 0x17.
    return word == 0x17
  }
}
