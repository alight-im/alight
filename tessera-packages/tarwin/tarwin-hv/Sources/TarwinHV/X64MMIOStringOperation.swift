/// Scalar x64 string-instruction MMIO decoded from the stopped vCPU's exact
/// faulting instruction. STOS, LODS and SCAS each have exactly one memory
/// effect per iteration: the store to ES:(R)DI, the load from DS:(R)SI or
/// the comparison read at ES:(R)DI. One exit therefore represents exactly
/// one iteration. The type captures the count, index and accumulator images
/// at fault time, so a machine-owner register rewrite cannot become a second
/// operand fetch of the pending iteration.
///
/// The repeat prefixes compose in the architecture's interruptible model:
/// each completed iteration updates the index register and the count, and
/// the program counter steps off the instruction only when the repetition
/// ends. A continuing iteration reports a step of zero, so the next entry
/// re-executes the same bytes with the updated architectural state exactly
/// as hardware continues its own interrupted repetition. REPNE is refused
/// for STOS and LODS: the architecture gives the prefix no meaning there,
/// so it remains on the escape path rather than inventing behavior. REPE and
/// REPNE termination consume the comparison's zero flag exactly.
///
/// MOVS and CMPS are deliberately not represented: each of their iterations
/// has two memory effects at two independent addresses — source and
/// destination — and one contiguous exit record cannot express the ordered
/// pair without knowing which device owns which side. They remain on the
/// architectural escape path.
public enum X64MMIOStringKind {
  case stos, lods, scas
}

public struct X64MMIOStringOperation {
  public let address: UInt64
  /// Bytes in one iteration's memory access: one, two, four or eight.
  public let width: UInt64
  public let instructionLength: UInt64
  public let kind: X64MMIOStringKind
  /// True for STOS, the only writing form.
  public let write: Bool

  /// 0 no repeat, 1 the 0xf3 repeat, 2 the 0xf2 repeat-not-equal form.
  private let repeatForm: UInt8
  /// The full accumulator image at fault time.
  private let accumulator: UInt64
  /// The count register at fault time, before this iteration's decrement.
  /// Only the address-width low bits are architectural, but the full image
  /// is retained so a sixteen-bit update preserves the upper lane exactly.
  private let count: UInt64
  /// The index register of this iteration at fault time: RSI for LODS, RDI
  /// otherwise, retained full-width for the same lane-preservation reason.
  private let index: UInt64
  /// Signed per-iteration index delta in two's complement: +/- `width`.
  private let delta: UInt64
  /// Index and count width in bits: 16, 32 or 64.
  private let addressBits: UInt64

  /// Decode one EPT/NPT data violation caused by the memory effect of one
  /// string-instruction iteration. The qualification, length, fetch and
  /// registration contracts are the same as `X64MMIOAccess`'s. `flags` is
  /// the stopped RFLAGS image, whose direction bit decides the sign of the
  /// index update. `readGPR` is architectural ModRM-order register access;
  /// it is consulted only after the encoding, width, address and device
  /// registration have all been proven.
  public init?(
    qualification: UInt64,
    guestPhysicalAddress: UInt64,
    instructionLength reportedLength: UInt64?,
    longMode: Bool,
    defaultOperand16: Bool,
    flags: UInt64,
    readGPR: (UInt64) -> UInt64,
    fetch: (UInt64) -> UInt8?,
    registered: (UInt64, UInt64) -> Bool
  ) {
    let readFault = qualification & 1 != 0
    let writeFault = qualification & 2 != 0
    guard readFault != writeFault,
      qualification & 4 == 0,
      qualification & (1 << 6) != 0,
      reportedLength.map({ $0 != 0 && $0 <= 15 }) ?? true
    else { return nil }

    var byteOffset = 0
    func nextByte() -> UInt8? {
      guard byteOffset < 15, let byte = fetch(UInt64(byteOffset)) else { return nil }
      byteOffset += 1
      return byte
    }

    var operandOverride = false
    var addressOverride = false
    var rexW = false
    var repeatForm: UInt8 = 0
    var opcode: UInt8 = 0
    var haveOpcode = false

    while !haveOpcode {
      guard let byte = nextByte() else { return nil }
      switch byte {
      case 0xf0:
        // LOCK with the plain string forms is architecturally undefined; a
        // real memory exit cannot be caused by bytes the processor would
        // have rejected before the access.
        return nil
      case 0x66:
        rexW = false
        operandOverride = true
      case 0x67:
        rexW = false
        addressOverride = true
      case 0xf3:
        rexW = false
        repeatForm = 1
      case 0xf2:
        rexW = false
        repeatForm = 2
      case 0x26, 0x2e, 0x36, 0x3e, 0x64, 0x65:
        // Segment selection is already reflected in the faulting address.
        rexW = false
      case 0x40...0x4f where longMode:
        // A REX byte is authority only when it immediately precedes the
        // opcode; an intervening legacy prefix cancels it.
        rexW = byte & 8 != 0
      case 0x0f:
        // No string instruction lives in the extended opcode maps.
        return nil
      default:
        opcode = byte
        haveOpcode = true
      }
      if byteOffset > 15 { return nil }
    }

    let kind: X64MMIOStringKind
    let byteForm: Bool
    switch opcode {
    case 0xaa, 0xab:
      kind = .stos
      byteForm = opcode == 0xaa
    case 0xac, 0xad:
      kind = .lods
      byteForm = opcode == 0xac
    case 0xae, 0xaf:
      kind = .scas
      byteForm = opcode == 0xae
    default:
      return nil
    }
    // REPNE is defined only for the comparisons. The write bit is exact
    // direction evidence: STOS faults on its store, the others on their read.
    guard kind == .scas || repeatForm != 2,
      kind == .stos ? writeFault : readFault
    else { return nil }

    let default16 = !longMode && defaultOperand16
    let operandWidth: UInt64 = rexW ? 8 : ((default16 != operandOverride) ? 2 : 4)
    let accessWidth: UInt64 = byteForm ? 1 : operandWidth
    let addressWidth: UInt64
    if longMode {
      addressWidth = addressOverride ? 32 : 64
    } else {
      addressWidth = (default16 != addressOverride) ? 16 : 32
    }

    let instructionLength = reportedLength ?? UInt64(byteOffset)
    guard byteOffset == Int(instructionLength) else { return nil }
    width = accessWidth
    guard width == 1 || width == 2 || width == 4 || width == 8,
      guestPhysicalAddress <= UInt64.max - (width - 1),
      registered(guestPhysicalAddress, width)
    else { return nil }

    // Register authority is consulted only after malformed bytes can no
    // longer observe it through the callback.
    let accumulator = readGPR(0)
    let fullCount = readGPR(1)
    let fullIndex = readGPR(kind == .lods ? 6 : 7)
    let addressMask = Self.addressMask(addressWidth)
    let count = fullCount & addressMask
    if repeatForm != 0 && count == 0 {
      // A zero count performs no iteration and no memory access, so fault
      // evidence of one is contradictory.
      return nil
    }

    self.address = guestPhysicalAddress
    self.instructionLength = instructionLength
    self.kind = kind
    write = kind == .stos
    self.repeatForm = repeatForm
    self.accumulator = accumulator
    self.count = fullCount
    index = fullIndex
    let descending = flags & (UInt64(1) << 10) != 0
    delta = descending ? UInt64(0) &- width : width
    addressBits = addressWidth
  }

  private static func addressMask(_ bits: UInt64) -> UInt64 {
    bits == 64 ? UInt64.max : (UInt64(1) << bits) - 1
  }

  /// Merge one address-width arithmetic result into the stopped register
  /// image: sixty-four-bit addressing replaces the register, thirty-two-bit
  /// addressing zero-extends and sixteen-bit addressing replaces only the
  /// low lane.
  private func sizedWriteback(_ original: UInt64, _ updated: UInt64) -> UInt64 {
    switch addressBits {
    case 64: return updated
    case 32: return updated & 0xffff_ffff
    default: return (original & ~UInt64(0xffff)) | (updated & 0xffff)
    }
  }

  /// The register indexes an iteration writes, in architectural ModRM
  /// order: the index register and, while repeating, the count.
  private func writeIndexAndCount(writeGPR: (UInt64, UInt64) -> Void) {
    let mask = Self.addressMask(addressBits)
    let updatedIndex = ((index & mask) &+ delta) & mask
    let indexRegister: UInt64 = kind == .lods ? 6 : 7
    writeGPR(indexRegister, sizedWriteback(index, updatedIndex))
    if repeatForm != 0 {
      writeGPR(1, sizedWriteback(count, ((count & mask) &- 1) & mask))
    }
  }

  /// True when another iteration follows this one. `zeroFlag` is the
  /// comparison result of the SCAS iteration just completed; plain repeats
  /// ignore it.
  private func continues(zeroFlag: Bool) -> Bool {
    guard repeatForm != 0 else { return false }
    let mask = Self.addressMask(addressBits)
    let remaining = ((count & mask) &- 1) & mask
    guard remaining != 0 else { return false }
    switch kind {
    case .scas:
      // REPE continues while equal, REPNE while unequal.
      return repeatForm == 1 ? zeroFlag : !zeroFlag
    case .stos, .lods:
      return true
    }
  }

  /// The program-counter step of a completed iteration: zero while the
  /// repeat continues the same instruction.
  private func step(zeroFlag: Bool) -> UInt64 {
    continues(zeroFlag: zeroFlag) ? 0 : instructionLength
  }

  /// The device-store exit of one STOS iteration. Its data word is the
  /// accumulator's low width bytes captured at fault time.
  public func writeExit() -> ExitRecord {
    ExitRecord(
      reason: .mmio, address: address, width: width, write: true,
      data: accumulator & X64MMIOReadOperation.mask(width),
      registerIndex: x64MMIONoTargetRegister)
  }

  /// The device-read exit of one LODS or SCAS iteration.
  public func readExit() -> ExitRecord {
    ExitRecord(
      reason: .mmio, address: address, width: width, write: false, data: 0,
      registerIndex: x64MMIONoTargetRegister)
  }

  /// Retire one STOS iteration after the machine owner has accepted the
  /// store. The index and count updates publish through `writeGPR` in
  /// architectural ModRM order; the returned step is zero while the repeat
  /// continues.
  public func completeWrite(writeGPR: (UInt64, UInt64) -> Void) -> UInt64 {
    writeIndexAndCount(writeGPR: writeGPR)
    return step(zeroFlag: false)
  }

  /// Apply the device bytes of one LODS iteration: the accumulator lane
  /// merges exactly like the scalar MOV load completion, with a four-byte
  /// load zeroing the upper half of RAX.
  public func completeLoad(_ value: UInt64, writeGPR: (UInt64, UInt64) -> Void) -> UInt64 {
    let mask = X64MMIOReadOperation.mask(width)
    let memory = value & mask
    let writeback: UInt64
    if width == 8 {
      writeback = memory
    } else if width == 4 {
      writeback = memory & 0xffff_ffff
    } else if width == 2 {
      writeback = (accumulator & ~UInt64(0xffff)) | (memory & 0xffff)
    } else {
      writeback = (accumulator & ~UInt64(0xff)) | (memory & 0xff)
    }
    writeGPR(0, writeback)
    writeIndexAndCount(writeGPR: writeGPR)
    return step(zeroFlag: false)
  }

  /// Apply the device bytes of one SCAS iteration. The comparison subtracts
  /// the memory bytes from the accumulator lane exactly like CMP, and the
  /// repeat termination consumes the resulting zero flag. The returned image
  /// is the complete architectural RFLAGS value after the iteration.
  public func completeCompare(
    _ value: UInt64, flags: UInt64, writeGPR: (UInt64, UInt64) -> Void
  ) -> (step: UInt64, flags: UInt64) {
    let mask = X64MMIOReadOperation.mask(width)
    let arithmetic = X64MMIOReadOperation.arithmetic(
      .cmp, left: accumulator & mask, right: value & mask, width: width,
      inputFlags: flags, flags: flags)
    writeIndexAndCount(writeGPR: writeGPR)
    return (step(zeroFlag: arithmetic.result == 0), arithmetic.flags)
  }
}
