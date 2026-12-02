/// Scalar x64 MOV-family MMIO decoded from the stopped vCPU's exact faulting
/// instruction. The caller owns the halted CPU and supplies an instruction
/// fetch that is both translation-checked and nonfaulting; bytes are requested
/// by offset from the instruction start. Unsupported or inconsistent decode
/// never becomes an MMIO effect: it remains a guest exception for the VMM's
/// architectural escape path.
///
/// VMX supplies the access kind and faulting guest-physical address, but not
/// the operand width or register. Width, immediate data and target ownership
/// therefore come only from the exact instruction encoding. Read-modify-write
/// instructions are deliberately not represented as one exit: a single
/// direction/data tuple cannot express their two ordered MMIO effects.
public let x64MMIONoTargetRegister = UInt64.max

public struct X64MMIOAccess {
  public let address: UInt64
  /// Bytes in the memory access, not necessarily the destination register width.
  public let width: UInt64
  public let write: Bool
  /// Architectural ModRM order: RAX, RCX, RDX, RBX, RSP, RBP, RSI, RDI, R8...R15.
  /// Immediate stores have no register operand and use x64MMIONoTargetRegister.
  public let register: UInt64
  public let instructionLength: UInt64

  private let outputWidth: UInt64
  private let signExtend: Bool
  private let byteLane: UInt64
  private let immediate: UInt64?
  private let originalRegister: UInt64

  /// Decode one EPT/NPT data violation. `qualification` is the VMX exit
  /// qualification or the equivalent SVM access bits normalized to bits 0
  /// (read), 1 (write), 2 (instruction fetch) and 6 (linear address valid).
  /// The exact instruction length must be the length reported by the hardware;
  /// accepting a prefix would let trailing bytes become a second instruction.
  /// SVM reports no length for a nested page fault (nRIP is defined only for
  /// instruction intercepts), so its caller passes `nil`: the length is then
  /// the decoded length, bounded by the bytes the VMCB's decode assist holds
  /// (`fetch` returns nil past them), and `instructionLength` reports it.
  public init?(
    qualification: UInt64,
    guestPhysicalAddress: UInt64,
    instructionLength reportedLength: UInt64?,
    longMode: Bool,
    defaultOperand16: Bool,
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
    func skipBytes(_ count: Int) -> Bool {
      guard count >= 0 else { return false }
      for _ in 0..<count {
        if nextByte() == nil { return false }
      }
      return true
    }

    var operandOverride = false
    var addressOverride = false
    var rexPresent = false
    var rexW = false
    var rexR = false
    var opcode: UInt8 = 0
    var haveOpcode = false

    while !haveOpcode {
      guard let byte = nextByte() else { return nil }
      switch byte {
      case 0xf0:
        // LOCK is not defined for the scalar MOV forms represented here. A
        // hardware memory exit cannot be caused by an instruction the CPU
        // would instead have rejected, so fail closed on contradictory bytes.
        return nil
      case 0x66:
        operandOverride = true
        rexPresent = false
      case 0x67:
        addressOverride = true
        rexPresent = false
      case 0xf2, 0xf3, 0x26, 0x2e, 0x36, 0x3e, 0x64, 0x65:
        // Repeated scalar MOV is still one memory access; segment override
        // selection affects translation, which the caller's fault address
        // already records, not width or register ownership.
        rexPresent = false
      case 0x40...0x4f where longMode:
        rexPresent = true
        rexW = byte & 8 != 0
        rexR = byte & 4 != 0
      default:
        opcode = byte
        haveOpcode = true
      }
      if byteOffset > 15 { return nil }
    }

    let default16 = !longMode && defaultOperand16
    let operandWidth: UInt64 = rexW ? 8 : ((default16 != operandOverride) ? 2 : 4)
    let defaultAddress16 = !longMode && defaultOperand16
    let addressWidth: UInt64
    if longMode {
      addressWidth = addressOverride ? 32 : 64
    } else {
      addressWidth = (defaultAddress16 != addressOverride) ? 16 : 32
    }

    var accessWidth: UInt64 = 0
    var outputWidth: UInt64 = 0
    var signExtend = false
    var byteLane: UInt64 = 0
    var immediate: UInt64? = nil
    var target: UInt64? = nil
    var usesModRM = true
    var usesRegister = true
    var requiresZeroOpcodeDigit = false
    var byteRegisterOperand = false

    func operandRegister(_ digit: UInt64, byteWidth: Bool) -> (UInt64, UInt64) {
      if byteWidth {
        if rexPresent {
          return (digit + (rexR ? 8 : 0), 0)
        }
        // Without any REX byte, ModRM register codes 4...7 select AH/CH/DH/BH.
        // The architectural GPR number remains 0...3 and bit lane one is the
        // high byte. With REX they are SPL/BPL/SIL/DIL instead.
        if digit >= 4 { return (digit - 4, 1) }
        return (digit, 0)
      }
      return (digit + (rexPresent && rexR ? 8 : 0), 0)
    }

    func consumeModRMDisplacement(_ modrm: UInt8) -> Bool {
      let mod = UInt64(modrm >> 6)
      let rm = UInt64(modrm & 7)
      var displacement = 0
      if addressWidth == 16 {
        if mod == 0 && rm == 6 {
          displacement = 2
        } else if mod == 1 {
          displacement = 1
        } else if mod == 2 {
          displacement = 2
        }
      } else {
        if rm == 4 {
          guard let sib = nextByte() else { return false }
          if mod == 0 && sib & 7 == 5 { displacement = 4 }
        }
        if mod == 0 && rm == 5 {
          displacement = 4
        } else if mod == 1 && displacement == 0 {
          displacement = 1
        } else if mod == 2 {
          displacement = 4
        }
      }
      return skipBytes(displacement)
    }

    switch opcode {
    case 0x88, 0x89:
      guard writeFault else { return nil }
      accessWidth = opcode == 0x88 ? 1 : operandWidth
      outputWidth = accessWidth
      byteRegisterOperand = accessWidth == 1
    case 0x8a, 0x8b:
      guard readFault else { return nil }
      accessWidth = opcode == 0x8a ? 1 : operandWidth
      outputWidth = accessWidth
      byteRegisterOperand = accessWidth == 1
    case 0xc6, 0xc7:
      guard writeFault else { return nil }
      accessWidth = opcode == 0xc6 ? 1 : operandWidth
      outputWidth = accessWidth
      usesRegister = false
      requiresZeroOpcodeDigit = true
    case 0xa0, 0xa1:
      guard readFault else { return nil }
      usesModRM = false
      accessWidth = opcode == 0xa0 ? 1 : operandWidth
      outputWidth = accessWidth
      target = 0
    case 0xa2, 0xa3:
      guard writeFault else { return nil }
      usesModRM = false
      accessWidth = opcode == 0xa2 ? 1 : operandWidth
      outputWidth = accessWidth
      target = 0
    case 0x63:
      // MOVSDX exists only in 64-bit mode. In legacy opcode maps 0x63 is ARPL,
      // a read-modify-write form this single-exit representation must not invent.
      guard readFault, longMode else { return nil }
      accessWidth = operandWidth == 2 ? 2 : 4
      outputWidth = operandWidth
      signExtend = true
    case 0x0f:
      guard let extended = nextByte() else { return nil }
      guard readFault else { return nil }
      switch extended {
      case 0xb6, 0xbe:
        accessWidth = 1
      case 0xb7, 0xbf:
        accessWidth = 2
      default:
        return nil
      }
      outputWidth = operandWidth
      signExtend = extended == 0xbe || extended == 0xbf
    default:
      return nil
    }

    if usesModRM {
      guard let modrm = nextByte() else { return nil }
      let mod = modrm >> 6
      guard mod != 3 else { return nil }
      let digit = UInt64((modrm >> 3) & 7)
      if requiresZeroOpcodeDigit {
        guard digit == 0 else { return nil }
      } else if usesRegister {
        let decoded = operandRegister(digit, byteWidth: byteRegisterOperand)
        target = decoded.0
        byteLane = decoded.1
      }
      guard consumeModRMDisplacement(modrm) else { return nil }
    } else {
      guard skipBytes(Int(addressWidth / 8)) else { return nil }
    }

    if opcode == 0xc6 || opcode == 0xc7 {
      let immediateBytes = accessWidth == 1 ? 1 : (accessWidth == 2 ? 2 : 4)
      var value: UInt64 = 0
      for shiftIndex in 0..<immediateBytes {
        guard let byte = nextByte() else { return nil }
        value |= UInt64(byte) << UInt64(shiftIndex * 8)
      }
      if accessWidth == 8 && value & 0x8000_0000 != 0 {
        value |= 0xffff_ffff_0000_0000
      }
      immediate = value
    }

    let instructionLength = reportedLength ?? UInt64(byteOffset)
    guard byteOffset == Int(instructionLength) else { return nil }
    width = accessWidth
    guard width == 1 || width == 2 || width == 4 || width == 8,
      guestPhysicalAddress <= UInt64.max - (width - 1),
      registered(guestPhysicalAddress, width)
    else { return nil }

    address = guestPhysicalAddress
    write = writeFault
    register = target ?? x64MMIONoTargetRegister
    self.instructionLength = instructionLength
    self.outputWidth = outputWidth
    self.signExtend = signExtend
    self.byteLane = byteLane
    self.immediate = immediate
    originalRegister = target.map(readGPR) ?? 0
  }

  private static func mask(_ width: UInt64) -> UInt64 {
    width == 8 ? UInt64.max : (UInt64(1) << (width * 8)) - 1
  }

  private func registerValue(_ value: UInt64) -> UInt64 {
    if width == 1 && byteLane != 0 { return (value >> 8) & 0xff }
    return value & Self.mask(width)
  }

  public func exit(readGPR: (UInt64) -> UInt64) -> ExitRecord {
    var data: UInt64 = 0
    if write {
      if let immediate {
        data = immediate & Self.mask(width)
      } else if register != x64MMIONoTargetRegister {
        data = registerValue(readGPR(register))
      }
    }
    return ExitRecord(
      reason: .mmio, address: address, width: width, write: write, data: data,
      registerIndex: register)
  }

  /// Complete a successfully serviced read against the same stopped vCPU. Byte
  /// and word writes preserve the unaffected architectural bits; a 32-bit
  /// register write zero-extends, and MOVZX/MOVSX/MOVSXD extend only the
  /// access-width value after the device supplied it.
  public func completeLoad(_ value: UInt64, writeGPR: (UInt64, UInt64) -> Void) {
    guard !write, register != x64MMIONoTargetRegister else { return }
    let accessMask = Self.mask(width)
    var data = value & accessMask
    if signExtend && data & (UInt64(1) << (width * 8 - 1)) != 0 {
      data |= ~accessMask
    }
    data &= Self.mask(outputWidth)

    let result: UInt64
    if outputWidth == 8 {
      result = data
    } else if outputWidth == 4 {
      result = data & 0xffff_ffff
    } else if outputWidth == 2 {
      result = (originalRegister & ~UInt64(0xffff)) | (data & 0xffff)
    } else {
      let shift = byteLane * 8
      let laneMask = UInt64(0xff) << shift
      result = (originalRegister & ~laneMask) | ((data & 0xff) << shift)
    }
    writeGPR(register, result)
  }
}
