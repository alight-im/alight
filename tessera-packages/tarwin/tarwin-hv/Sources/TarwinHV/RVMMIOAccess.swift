/// Explicit scalar VS loads/stores faulting in an unbacked device aperture.
/// The caller owns the halted vCPU and both translation regimes. If htinst
/// is zero, fetch must read immutable, executable guest *virtual* text under
/// those same translations, or return nil (including a missing second half).
///
/// Integer targets use `register` values 0...31. Scalar floating-point targets
/// use `rvMMIOFloatingRegisterBase` plus the architectural f-register number,
/// so the two architectural register banks never alias in an exit record. A
/// narrower floating-point load is NaN-boxed into the upper bits on completion,
/// while a floating-point store transfers only the low width bits, as required
/// for FLH/FSH, FLW/FSW and FLD/FSD. Wider scalar floating-point memory forms
/// are outside this 64-bit scalar MMIO contract and are rejected.
public let rvMMIOFloatingRegisterBase = UInt64(32)

public struct RVMMIOAccess {
  public let address, width, register, nextPC: UInt64
  public let write: Bool
  private let signed: Bool
  private let floating: Bool
  public init?(
    cause: UInt64, hstatus: UInt64, stval: UInt64, htval: UInt64,
    htinst: UInt64, pc: UInt64, vsatp: UInt64, readGPR: (UInt64) -> UInt64,
    fetch: (UInt64) -> UInt16?,
    registered: (UInt64, UInt64) -> Bool
  ) {
    guard hstatus & 0xc0 == 0xc0, cause == 21 || cause == 23, pc & 1 == 0,
      htval > 0, htval < (1 << 48)
    else { return nil }
    address = (htval << 2) | (stval & 3)
    write = cause == 23
    var inst: UInt64
    let length: UInt64
    if htinst != 0 {
      // Bit 0 excludes implicit page-table walk pseudoinstructions. Bit 1
      // distinguishes a transformed compressed instruction (expanded to I).
      guard htinst >> 32 == 0, htinst & 1 == 1, htinst & 0xf8000 == 0 else { return nil }
      inst = htinst | 2
      length = htinst & 2 == 0 ? 2 : 4
    } else {
      // With no transformed instruction, a G-stage fault during an implicit
      // VS page walk cannot be distinguished by cause. Only retry Bare here.
      guard vsatp == 0, stval == address, let first = fetch(pc) else { return nil }
      inst = UInt64(first)
      if inst & 3 == 3 {
        guard inst & 31 != 31, pc <= UInt64.max - 4, let high = fetch(pc + 2) else { return nil }
        inst |= UInt64(high) << 16
        length = 4
      } else {
        length = 2
      }
    }
    guard pc <= UInt64.max - length else { return nil }
    nextPC = pc + length
    if inst & 3 == 3 {
      let opcode = inst & 0x7f
      let kind = (inst >> 12) & 7
      let integerOpcode = write ? UInt64(0x23) : UInt64(0x03)
      let floatingOpcode = write ? UInt64(0x27) : UInt64(0x07)
      if opcode == integerOpcode {
        guard kind < (write ? 4 : 7) else { return nil }
        floating = false
        signed = !write && kind < 4
      } else if opcode == floatingOpcode {
        // FLH/FSH are funct3 1, FLW/FSW funct3 2 and FLD/FSD funct3 3.
        // FLQ/FSQ are wider than the 64-bit scalar MMIO completion word and
        // remain architectural escape cases.
        guard kind >= 1 && kind <= 3 else { return nil }
        floating = true
        signed = false
      } else {
        return nil
      }
      width = 1 << (kind & 3)
      let rawRegister = (inst >> (write ? 20 : 7)) & 31
      register = floating ? rvMMIOFloatingRegisterBase + rawRegister : rawRegister
      let base = (inst >> 15) & 31
      let imm = write ? (inst >> 25) << 5 | (inst >> 7) & 31 : inst >> 20
      if htinst == 0 {
        let displacement = imm & 0x800 == 0 ? imm : imm | ~UInt64(0xfff)
        guard (base == 0 ? 0 : readGPR(base)) &+ displacement == stval else { return nil }
      } else if imm != 0 {
        return nil
      }
    } else {
      let q = inst & 3
      let kind = inst >> 13
      // C.LW/LD/SW/SD and C.FLD/FSD (prime-register), plus their SP-relative
      // forms. On RV64 the compressed single-precision floating-point forms
      // are RV32-only; the accepted floating-point forms are all width 8.
      // Quadrant-zero funct3 four is the Zcb byte/half memory row: its low
      // operation field selects C.LBU, C.LHU/C.LH, C.SB and C.SH. Those
      // forms are still one explicit scalar effect, so the same bounded exit
      // contract carries them when hardware has already admitted Zcb in the
      // guest. Other encodings in the row are reserved rather than MMIO.
      guard q == 0 || q == 2 else { return nil }
      let zcb = q == 0 && kind == 4
      if zcb {
        let zcbOperation = (inst >> 10) & 7
        if write {
          guard zcbOperation == 2 || zcbOperation == 3 else { return nil }
          // C.SH's encoding fixes bit six at zero; that bit belongs to the
          // byte form's two-bit displacement only, not to a signed store.
          guard zcbOperation == 2 || inst & 0x40 == 0 else { return nil }
          width = zcbOperation == 2 ? 1 : 2
        } else {
          guard zcbOperation == 0 || zcbOperation == 1 else { return nil }
          width = zcbOperation == 0 ? 1 : 2
        }
        floating = false
        // In the load row bit six is the signed-halfword selector. Byte and
        // unsigned-halfword loads zero-extend; only C.LH sign-extends.
        signed = !write && zcbOperation == 1 && inst & 0x40 != 0
      } else {
        if write {
          guard kind == 5 || kind == 6 || kind == 7 else { return nil }
          floating = kind == 5
        } else {
          guard kind == 1 || kind == 2 || kind == 3 else { return nil }
          floating = kind == 1
        }
        width = kind & 1 == 0 ? 4 : 8
        signed = !write && !floating
      }
      let rawRegister = q == 0 ? 8 + ((inst >> 2) & 7) : (inst >> (write ? 2 : 7)) & 31
      // The x0-reserved compressed load encoding is reserved only in the
      // integer form. F0 is an ordinary valid destination of C.FLDSP.
      guard write || q != 2 || floating || rawRegister != 0 else { return nil }
      register = floating ? rvMMIOFloatingRegisterBase + rawRegister : rawRegister
      let base = q == 0 ? 8 + ((inst >> 7) & 7) : 2
      let displacement: UInt64
      if q == 0 {
        if zcb {
          // Zcb's byte forms carry uimm[1] in encoding bit five and uimm[0]
          // in bit six. The half forms carry only the even displacement's
          // uimm[1] in bit five; bit six is operation evidence rather than a
          // low displacement bit, matching the architecture's natural half
          // alignment.
          displacement = width == 1
            ? (inst >> 4) & 2 | (inst >> 6) & 1
            : (inst >> 4) & 2
        } else {
          let extra = width == 4 ? (inst >> 4) & 4 | (inst << 1) & 64 : (inst << 1) & 192
          displacement = (inst >> 7) & 56 | extra
        }
      } else if write {
        displacement =
          width == 4
          ? (inst >> 7) & 60 | (inst >> 1) & 192
          : (inst >> 7) & 56 | (inst >> 1) & 448
      } else {
        displacement =
          (inst >> 7) & 32
          | (width == 4
            ? (inst >> 2) & 28 | (inst << 4) & 192
            : (inst >> 2) & 24 | (inst << 4) & 448)
      }
      // Reject a fault address in the middle of a decomposed misaligned access.
      guard readGPR(base) &+ displacement == stval else { return nil }
    }
    guard address % width == 0, registered(address, width) else { return nil }
  }
  /// Emit the memory effect. `readFPR` receives the raw architectural
  /// f-register number (without `rvMMIOFloatingRegisterBase`). Floating-point
  /// stores transfer the low width bits regardless of the register's upper
  /// NaN-boxing bits; integer x0 still supplies architectural zero.
  public func exit(readGPR: (UInt64) -> UInt64, readFPR: (UInt64) -> UInt64) -> ExitRecord {
    let mask = UInt64.max >> ((8 - width) * 8)
    var data = UInt64(0)
    if write {
      if floating {
        data = readFPR(register - rvMMIOFloatingRegisterBase) & mask
      } else if register != 0 {
        data = readGPR(register) & mask
      }
    }
    return ExitRecord(
      reason: .mmio, address: address, width: width, write: write,
      data: data, registerIndex: register)
  }
  public func completeLoad(_ value: UInt64, writeGPR: (UInt64, UInt64) -> Void) {
    guard !write else { return }
    let mask = UInt64.max >> ((8 - width) * 8)
    let data = value & mask
    if floating {
      // A narrower transfer into an f-register creates a legal NaN-boxed
      // value. FLD moves all 64 bits unchanged; FLH/FLW set the upper bits.
      writeGPR(register, width == 8 ? data : (~UInt64(0) << (width * 8)) | data)
      return
    }
    guard register != 0 else { return }
    writeGPR(register, signed && data & (1 << (width * 8 - 1)) != 0 ? data | ~mask : data)
  }
}
