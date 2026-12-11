/// Scalar x64 memory-read arithmetic decoded from the stopped vCPU's exact
/// faulting instruction. These instructions have one memory effect — the
/// read — but their architectural result is not a plain load of those bytes:
/// CMP writes only flags, and the memory-source ADD/OR/ADC/SBB/AND/SUB/XOR
/// forms write an arithmetic result to a register as well as flags. The
/// ordinary MMIO load completion cannot represent either shape. This type
/// carries the non-memory operand captured when the instruction faulted and
/// applies the exact arithmetic when the machine owner supplies the device
/// bytes.
///
/// The decoder accepts the memory-source integer forms 0x02/0x03 through
/// 0x32/0x33 in the seven ALU families, CMP's register/memory forms
/// 0x38...0x3b, CMP's immediate forms 0x80, 0x81 and 0x83 with opcode
/// digit seven, the TEST register and immediate forms 0x84/0x85 and
/// 0xf6/0xf7 digit zero, and the read-only BT forms 0x0f a3 and 0x0f ba
/// digit four. It does not collapse memory-destination read-modify-write
/// instructions into this read-only shape.
public enum X64MMIOArithmeticKind {
  case add, or, adc, sbb, and, sub, xor, cmp
  case test, bt
  case inc, dec, not, neg
  case bts, btr, btc
}

public struct X64MMIOReadOperation {
  public let address: UInt64
  /// Bytes in the memory access: one, two, four or eight.
  public let width: UInt64
  public let instructionLength: UInt64
  /// Architectural ModRM order for a register target, or
  /// `x64MMIONoTargetRegister` for CMP.
  public let register: UInt64
  public let kind: X64MMIOArithmeticKind

  /// True when memory is the left arithmetic operand. That is possible only
  /// for `cmp r/m, r` and `cmp r/m, imm`; the register-destination ALU forms
  /// and `cmp r, r/m` all use memory as the right operand.
  private let memoryIsLeft: Bool
  /// The non-memory operand, captured at fault time and masked to the access
  /// width. A pending instruction cannot observe a later machine-owner
  /// register rewrite as a second operand fetch.
  private let operand: UInt64
  /// The destination register's complete image at fault time, used only to
  /// preserve the architectural bits a byte or word writeback does not own.
  private let originalRegister: UInt64
  /// RFLAGS at fault time. ADC and SBB consume its carry bit as an
  /// architectural input; for logical operations the otherwise undefined AF
  /// output deterministically preserves this input image.
  private let inputFlags: UInt64
  private let byteLane: UInt64

  static func mask(_ width: UInt64) -> UInt64 {
    width == 8 ? UInt64.max : (UInt64(1) << (width * 8)) - 1
  }

  static func signExtended(_ value: UInt64, fromBytes bytes: UInt64, width: UInt64) -> UInt64 {
    let bits = bytes * 8
    var result = value
    if bits < 64, value & (UInt64(1) << (bits - 1)) != 0 {
      result |= ~((UInt64(1) << bits) - 1)
    }
    return result & mask(width)
  }

  /// Decode one EPT/NPT data read violation. The qualification, length,
  /// fetch and registration contracts are the same as `X64MMIOAccess`'s;
  /// unlike that decoder this type refuses every write fault because every
  /// instruction represented here has a read-only memory operand.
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
    guard readFault, !writeFault,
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
    // A REX byte is authority only when it immediately precedes the opcode.
    // An intervening legacy prefix cancels its width and register-extension
    // bits even though the byte remains part of the instruction length.
    var rexPresent = false
    var rexW = false
    var rexR = false
    var opcodeEscape = false
    var opcode: UInt8 = 0
    var haveOpcode = false

    while !haveOpcode {
      guard let byte = nextByte() else { return nil }
      // No legacy prefix may intervene between 0x0f and its opcode byte.
      if opcodeEscape {
        opcode = byte
        haveOpcode = true
        continue
      }
      switch byte {
      case 0xf0:
        // LOCK is undefined for CMP and for every memory-source register
        // operation represented here: no represented instruction writes the
        // memory operand. A real memory exit cannot be caused by bytes the
        // processor would have rejected before the access.
        return nil
      case 0x66:
        rexW = false
        rexR = false
        operandOverride = true
        rexPresent = false
      case 0x67:
        rexW = false
        rexR = false
        addressOverride = true
        rexPresent = false
      case 0xf2, 0xf3:
        // Repeat bytes have no string meaning on these integer operations
        // and do not change the memory effect. They remain prefix bytes for
        // exact length decode.
        rexW = false
        rexR = false
        rexPresent = false
      case 0x26, 0x2e, 0x36, 0x3e, 0x64, 0x65:
        // Segment selection is already reflected in the faulting address.
        rexW = false
        rexR = false
        rexPresent = false
      case 0x40...0x4f where longMode:
        rexPresent = true
        rexW = byte & 8 != 0
        rexR = byte & 4 != 0
      default:
        // 0x0f introduces a two-byte opcode. A second escape byte is never
        // part of the integer encodings represented here.
        if byte == 0x0f {
          guard !opcodeEscape else { return nil }
          opcodeEscape = true
        } else {
          opcode = byte
          haveOpcode = true
        }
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
    var memoryIsLeft = false
    var usesRegisterOperand = true
    var requiredDigit: UInt64?
    var byteRegisterOperand = false
    var writesRegister = true
    let operation: X64MMIOArithmeticKind

    if opcodeEscape {
      switch opcode {
      case 0xa3:
        operation = .bt
        memoryIsLeft = true
        writesRegister = false
      case 0xba:
        operation = .bt
        memoryIsLeft = true
        writesRegister = false
        usesRegisterOperand = false
        requiredDigit = 4
      default:
        return nil
      }
    } else {
      switch opcode {
      case 0x02, 0x03: operation = .add
      case 0x0a, 0x0b: operation = .or
      case 0x12, 0x13: operation = .adc
      case 0x1a, 0x1b: operation = .sbb
      case 0x22, 0x23: operation = .and
      case 0x2a, 0x2b: operation = .sub
      case 0x32, 0x33: operation = .xor
      case 0x38, 0x39:
        operation = .cmp
        memoryIsLeft = true
        writesRegister = false
      case 0x3a, 0x3b:
        operation = .cmp
        writesRegister = false
      case 0x80, 0x81, 0x83:
        operation = .cmp
        memoryIsLeft = true
        writesRegister = false
        usesRegisterOperand = false
        requiredDigit = 7
      case 0x84, 0x85:
        operation = .test
        memoryIsLeft = true
        writesRegister = false
      case 0xf6, 0xf7:
        operation = .test
        memoryIsLeft = true
        writesRegister = false
        usesRegisterOperand = false
        requiredDigit = 0
      default:
        return nil
      }
    }

    switch opcode {
    case 0x80, 0xf6:
      accessWidth = 1
    case 0x81, 0x83, 0xf7:
      accessWidth = operandWidth
    default:
      accessWidth = opcodeEscape ? operandWidth : ((opcode & 1) == 0 ? 1 : operandWidth)
    }
    byteRegisterOperand = accessWidth == 1

    guard let modrm = nextByte() else { return nil }
    let mod = modrm >> 6
    guard mod != 3 else { return nil }
    let digit = UInt64((modrm >> 3) & 7)
    var registerIndex: UInt64 = 0
    var byteLane: UInt64 = 0
    if let requiredDigit {
      // Other digits of these groups are either memory read-modify-write
      // instructions or operations with additional register effects, never
      // this read-only shape.
      guard digit == requiredDigit else { return nil }
    } else {
      if byteRegisterOperand {
        if rexPresent {
          registerIndex = digit + (rexR ? 8 : 0)
        } else if digit >= 4 {
          // Without REX, codes four through seven are AH/CH/DH/BH. Their
          // architectural GPR number is zero through three and the byte is
          // lane one.
          registerIndex = digit - 4
          byteLane = 1
        } else {
          registerIndex = digit
        }
      } else {
        registerIndex = digit + (rexPresent && rexR ? 8 : 0)
      }
    }

    // Consume the ModRM addressing bytes exactly. The effective address
    // itself is the fault evidence supplied by hardware; this decode needs
    // only the instruction length, but the length depends on the same 16-,
    // 32- and 64-bit ModRM/SIB/displacement rules as the access.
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
        guard let sib = nextByte() else { return nil }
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
    guard skipBytes(displacement) else { return nil }

    var immediateOperand: UInt64 = 0
    if !usesRegisterOperand {
      let immediateBytes: UInt64
      switch opcode {
      case 0x80, 0x83, 0xf6, 0xba:
        immediateBytes = 1
      default:
        immediateBytes = accessWidth == 2 ? 2 : 4
      }
      var immediate: UInt64 = 0
      for shiftIndex in 0..<immediateBytes {
        guard let byte = nextByte() else { return nil }
        immediate |= UInt64(byte) << (shiftIndex * 8)
      }
      immediateOperand = Self.signExtended(immediate, fromBytes: immediateBytes, width: accessWidth)
    }

    let instructionLength = reportedLength ?? UInt64(byteOffset)
    guard byteOffset == Int(instructionLength) else { return nil }
    width = accessWidth
    guard width == 1 || width == 2 || width == 4 || width == 8,
      guestPhysicalAddress <= UInt64.max - (width - 1),
      registered(guestPhysicalAddress, width)
    else { return nil }

    // Register authority is consulted only after the encoding, length,
    // width, address and device registration have all been proven. Until
    // then malformed bytes cannot even observe a guest register through the
    // decoder callback.
    let operand: UInt64
    let originalRegister: UInt64
    if usesRegisterOperand {
      let raw = readGPR(registerIndex)
      originalRegister = raw
      operand = accessWidth == 1 && byteLane != 0 ? (raw >> 8) & 0xff : raw & Self.mask(accessWidth)
    } else {
      originalRegister = 0
      operand = immediateOperand
    }

    address = guestPhysicalAddress
    self.instructionLength = instructionLength
    self.memoryIsLeft = memoryIsLeft
    self.operand = operand
    self.originalRegister = originalRegister
    inputFlags = flags
    self.byteLane = byteLane
    self.register = writesRegister ? registerIndex : x64MMIONoTargetRegister
    kind = operation
  }

  /// The device-read exit. For a register-destination ALU form the register
  /// word is its architectural target; for CMP it is the no-target value
  /// because the only architectural result is RFLAGS.
  public func exit() -> ExitRecord {
    ExitRecord(
      reason: .mmio, address: address, width: width, write: false, data: 0,
      registerIndex: register)
  }

  private static func parityEven(_ value: UInt64) -> Bool {
    var ones = 0
    for bit in 0..<8 {
      if value & (UInt64(1) << bit) != 0 { ones += 1 }
    }
    return ones & 1 == 0
  }

  private static func applySZP(_ result: UInt64, width: UInt64, flags: inout UInt64) {
    if parityEven(result & 0xff) { flags |= UInt64(1) << 2 }
    if result == 0 { flags |= UInt64(1) << 6 }
    if result & (UInt64(1) << (width * 8 - 1)) != 0 { flags |= UInt64(1) << 7 }
  }

  private func registerWriteback(_ result: UInt64) -> UInt64 {
    let masked = result & Self.mask(width)
    if width == 8 { return masked }
    if width == 4 { return masked & 0xffff_ffff }
    if width == 2 { return (originalRegister & ~UInt64(0xffff)) | masked }
    let shift = byteLane * 8
    let laneMask = UInt64(0xff) << shift
    return (originalRegister & ~laneMask) | ((masked & 0xff) << shift)
  }

  /// Evaluate one integer ALU operation at `width` and produce both its
  /// width-masked result and the complete following RFLAGS image. `inputFlags`
  /// is the stopped image at instruction fetch time, so ADC and SBB cannot
  /// consume a carry bit rewritten while their memory exit was outstanding.
  static func arithmetic(
    _ kind: X64MMIOArithmeticKind, left: UInt64, right: UInt64, width: UInt64,
    inputFlags: UInt64, flags: UInt64
  ) -> (result: UInt64, flags: UInt64) {
    let mask = Self.mask(width)
    let left = left & mask
    let right = right & mask
    let sign = UInt64(1) << (width * 8 - 1)
    let statusMask = UInt64(1) | UInt64(1) << 2 | UInt64(1) << 4 | UInt64(1) << 6
      | UInt64(1) << 7 | UInt64(1) << 11
    let result: UInt64
    var carryOut = false
    var overflow = false
    var auxiliary: UInt64 = 0

    switch kind {
    case .add, .adc:
      let carryIn: UInt64 = kind == .adc ? inputFlags & 1 : 0
      if width == 8 {
        result = left &+ right &+ carryIn
        carryOut = result < left || (carryIn != 0 && result == left)
      } else {
        let full = left + right + carryIn
        result = full & mask
        carryOut = full > mask
      }
      overflow = (left ^ right) & sign == 0 && (left ^ result) & sign != 0
      auxiliary = (left ^ right ^ result) & 0x10
    case .cmp, .sub, .sbb:
      let borrowIn: UInt64 = kind == .sbb ? inputFlags & 1 : 0
      result = (left &- right &- borrowIn) & mask
      carryOut = borrowIn == 0 ? left < right : left <= right
      overflow = (left ^ right) & sign != 0 && (left ^ result) & sign != 0
      auxiliary = (left ^ right ^ result) & 0x10
    case .inc:
      result = (left &+ 1) & mask
      // INC is addition with one except that CF is architecturally
      // unchanged. Its overflow edge is maximum positive to minimum negative.
      carryOut = inputFlags & 1 != 0
      overflow = left == sign - 1
      auxiliary = (left ^ 1 ^ result) & 0x10
    case .dec:
      result = (left &- 1) & mask
      // DEC is subtraction of one with the same CF exception; its overflow
      // edge is minimum negative to maximum positive.
      carryOut = inputFlags & 1 != 0
      overflow = left == sign
      auxiliary = (left ^ 1 ^ result) & 0x10
    case .neg:
      result = (0 &- left) & mask
      carryOut = left != 0
      overflow = left == sign
      auxiliary = (left ^ result) & 0x10
    case .not:
      result = ~left & mask
    case .and, .test:
      result = left & right
    case .or:
      result = left | right
    case .xor:
      result = left ^ right
    case .bt, .bts, .btr, .btc:
      // The memory access is the bit-string unit hardware faulted on. Its
      // address already includes the bit-index displacement, so the index
      // inside this unit is the low log2(width-in-bits) part of the operand.
      let bitWidth = width * 8
      let bit = right & (bitWidth - 1)
      let selected = left & (UInt64(1) << bit) != 0
      switch kind {
      case .bt: result = left
      case .bts: result = left | (UInt64(1) << bit)
      case .btr: result = left & ~(UInt64(1) << bit)
      case .btc: result = left ^ (UInt64(1) << bit)
      default: result = left
      }
      carryOut = selected
    }

    // NOT is the one operation here with no flag result at all. For the bit
    // operations CF is the only defined flag result; the architecture leaves
    // the other status bits undefined, so this composition deterministically
    // preserves the completion image rather than inventing data-dependent
    // values. All other operations publish their defined status flags.
    var next: UInt64
    switch kind {
    case .not:
      next = flags
    case .bt, .bts, .btr, .btc:
      next = carryOut ? flags | 1 : flags & ~UInt64(1)
    default:
      next = flags & ~statusMask
      switch kind {
      case .add, .adc, .cmp, .sub, .sbb, .inc, .dec, .neg:
        if carryOut { next |= 1 }
        if auxiliary != 0 { next |= UInt64(1) << 4 }
        if overflow { next |= UInt64(1) << 11 }
      case .and, .test, .or, .xor:
        // AF is architecturally undefined for the logical operations. This
        // composition deterministically preserves the stopped bit rather than
        // inventing a data-dependent one; CF and OF remain architecturally
        // clear because they were cleared above.
        next |= inputFlags & (UInt64(1) << 4)
      default:
        break
      }
      Self.applySZP(result, width: width, flags: &next)
    }
    return (result, next)
  }

  /// Apply the supplied memory bytes and invoke `writeGPR` for the register
  ///-destination forms. The returned value is the complete stopped RFLAGS
  /// image after the instruction.
  public func completeLoad(
    _ value: UInt64, flags: UInt64, writeGPR: (UInt64, UInt64) -> Void
  ) -> UInt64 {
    let mask = Self.mask(width)
    let memory = value & mask
    let arithmetic = Self.arithmetic(
      kind, left: memoryIsLeft ? memory : operand, right: memoryIsLeft ? operand : memory,
      width: width, inputFlags: inputFlags, flags: flags)
    if register != x64MMIONoTargetRegister {
      writeGPR(register, registerWriteback(arithmetic.result))
    }
    return arithmetic.flags
  }

  /// Flags-only convenience form used by CMP and by tests of flag arithmetic.
  public func completeLoad(_ value: UInt64, flags: UInt64) -> UInt64 {
    completeLoad(value, flags: flags) { _, _ in }
  }
}

/// Scalar x64 memory-destination integer arithmetic decoded from the exact
/// faulting instruction. Unlike the memory-source forms above, one of these
/// instructions has two ordered device effects: the read that supplies the
/// arithmetic's left operand and the write that commits its result. The type
/// therefore never collapses both into one exit record. Its first exit is
/// the read; once the machine owner supplies those bytes, `writeExit` is the
/// same instruction's ordered write. RFLAGS is republished only when that
/// write completion retires the instruction.
///
/// The decoder covers ADD/OR/ADC/SBB/AND/SUB/XOR memory,register forms,
/// their group-one immediate forms, the unary INC/DEC/NOT/NEG groups and
/// the BTS/BTR/BTC memory bit-string forms. LOCK is deliberately refused:
/// two exits preserve effect order but cannot
/// provide the atomicity the prefix requires against another processor
/// accessing the same device. A locked instruction remains on the
/// architectural escape path rather than being emulated with a weaker
/// correctness contract.
public struct X64MMIOMemoryModifyOperation {
  public let address: UInt64
  /// Bytes in both memory effects: one, two, four or eight.
  public let width: UInt64
  public let instructionLength: UInt64
  public let kind: X64MMIOArithmeticKind

  /// The non-memory operand captured at fault time and masked to the access
  /// width. As for the read-only forms, a later machine-owner register write
  /// cannot become a second operand fetch of the same pending instruction.
  private let operand: UInt64
  private let inputFlags: UInt64
  private var writeData: UInt64?
  private var completedFlags: UInt64?

  /// Decode one EPT/NPT data violation caused by a memory-destination ALU
  /// instruction. Hardware access bits differ in whether a read-modify-write
  /// is reported as a write or as both a read and a write; the exact opcode
  /// is the authority that both effects exist. The decoder therefore requires
  /// the write bit and accepts either value of the read bit, while retaining
  /// the same exact length and registered-device evidence as the scalar MOV
  /// decoder. It is valid only for device ownership in which neither half of
  /// the access has already completed.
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
    guard qualification & 2 != 0,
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
    var opcodeEscape = false
    var opcode: UInt8 = 0
    var haveOpcode = false

    while !haveOpcode {
      guard let byte = nextByte() else { return nil }
      // No legacy prefix may intervene between 0x0f and its opcode byte.
      if opcodeEscape {
        opcode = byte
        haveOpcode = true
        continue
      }
      switch byte {
      case 0xf0:
        // LOCK is architectural for these memory-destination forms, unlike
        // CMP, but an ordered pair of independent machine-owner transactions
        // is not the atomic operation the instruction promises.
        return nil
      case 0x66:
        rexW = false
        rexR = false
        operandOverride = true
        rexPresent = false
      case 0x67:
        rexW = false
        rexR = false
        addressOverride = true
        rexPresent = false
      case 0xf2, 0xf3:
        rexW = false
        rexR = false
        rexPresent = false
      case 0x26, 0x2e, 0x36, 0x3e, 0x64, 0x65:
        rexW = false
        rexR = false
        rexPresent = false
      case 0x40...0x4f where longMode:
        rexPresent = true
        rexW = byte & 8 != 0
        rexR = byte & 4 != 0
      default:
        // 0x0f introduces a two-byte opcode. A second escape byte is never
        // part of the integer encodings represented here.
        if byte == 0x0f {
          guard !opcodeEscape else { return nil }
          opcodeEscape = true
        } else {
          opcode = byte
          haveOpcode = true
        }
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

    var usesRegisterOperand = true
    var immediateGroup = false
    var unaryGroup = false
    var operation: X64MMIOArithmeticKind
    if opcodeEscape {
      switch opcode {
      case 0xab: operation = .bts
      case 0xb3: operation = .btr
      case 0xbb: operation = .btc
      case 0xba:
        usesRegisterOperand = false
        immediateGroup = true
        operation = .bts
      default:
        return nil
      }
    } else {
      switch opcode {
      case 0x00, 0x01: operation = .add
      case 0x08, 0x09: operation = .or
      case 0x10, 0x11: operation = .adc
      case 0x18, 0x19: operation = .sbb
      case 0x20, 0x21: operation = .and
      case 0x28, 0x29: operation = .sub
      case 0x30, 0x31: operation = .xor
      case 0x80, 0x81, 0x83:
        usesRegisterOperand = false
        immediateGroup = true
        operation = .add
      case 0xfe, 0xff, 0xf6, 0xf7:
        usesRegisterOperand = false
        unaryGroup = true
        operation = .inc
      default:
        return nil
      }
    }

    let accessWidth: UInt64
    if opcodeEscape {
      accessWidth = operandWidth
    } else {
      switch opcode {
      case 0x80, 0xfe, 0xf6:
        accessWidth = 1
      case 0x81, 0x83, 0xff, 0xf7:
        accessWidth = operandWidth
      default:
        accessWidth = (opcode & 1) == 0 ? 1 : operandWidth
      }
    }
    let byteRegisterOperand = accessWidth == 1

    guard let modrm = nextByte() else { return nil }
    let mod = modrm >> 6
    guard mod != 3 else { return nil }
    let digit = UInt64((modrm >> 3) & 7)
    var registerIndex: UInt64 = 0
    var byteLane: UInt64 = 0
    if usesRegisterOperand {
      if byteRegisterOperand {
        if rexPresent {
          registerIndex = digit + (rexR ? 8 : 0)
        } else if digit >= 4 {
          registerIndex = digit - 4
          byteLane = 1
        } else {
          registerIndex = digit
        }
      } else {
        registerIndex = digit + (rexPresent && rexR ? 8 : 0)
      }
    } else if immediateGroup {
      if opcodeEscape {
        switch digit {
        case 5: operation = .bts
        case 6: operation = .btr
        case 7: operation = .btc
        default:
          // Digit four is BT: architectural read-only arithmetic represented
          // by X64MMIOReadOperation rather than a memory write.
          return nil
        }
      } else {
        switch digit {
        case 0: operation = .add
        case 1: operation = .or
        case 2: operation = .adc
        case 3: operation = .sbb
        case 4: operation = .and
        case 5: operation = .sub
        case 6: operation = .xor
        default:
          // Digit seven is CMP: architectural read-only arithmetic represented
          // by X64MMIOReadOperation rather than a memory write.
          return nil
        }
      }
    } else if unaryGroup {
      switch opcode {
      case 0xfe, 0xff:
        switch digit {
        case 0: operation = .inc
        case 1: operation = .dec
        default:
          // The other FF digits are control-transfer or stack effects rather
          // than arithmetic on the faulting memory cell itself.
          return nil
        }
      case 0xf6, 0xf7:
        switch digit {
        case 2: operation = .not
        case 3: operation = .neg
        default:
          // TEST is read-only and the multiplication/division digits have
          // register effects this composition does not represent.
          return nil
        }
      default:
        return nil
      }
    }

    // The effective address is the fault evidence supplied by hardware; the
    // displacement bytes still decide the exact instruction length.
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
        guard let sib = nextByte() else { return nil }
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
    guard skipBytes(displacement) else { return nil }

    var immediateOperand: UInt64 = 0
    if immediateGroup {
      let immediateBytes: UInt64
      switch opcode {
      case 0x80, 0x83, 0xba:
        immediateBytes = 1
      default:
        immediateBytes = accessWidth == 2 ? 2 : 4
      }
      var immediate: UInt64 = 0
      for shiftIndex in 0..<immediateBytes {
        guard let byte = nextByte() else { return nil }
        immediate |= UInt64(byte) << (shiftIndex * 8)
      }
      immediateOperand = X64MMIOReadOperation.signExtended(
        immediate, fromBytes: immediateBytes, width: accessWidth)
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
    let operand: UInt64
    if usesRegisterOperand {
      let raw = readGPR(registerIndex)
      operand = accessWidth == 1 && byteLane != 0 ? (raw >> 8) & 0xff : raw & X64MMIOReadOperation.mask(accessWidth)
    } else if immediateGroup {
      operand = immediateOperand
    } else {
      operand = 0
    }

    address = guestPhysicalAddress
    self.instructionLength = instructionLength
    self.operand = operand
    inputFlags = flags
    kind = operation
  }

  /// The first ordered device effect.
  public func readExit() -> ExitRecord {
    ExitRecord(
      reason: .mmio, address: address, width: width, write: false, data: 0,
      registerIndex: x64MMIONoTargetRegister)
  }

  /// Consume the machine owner's answer to the read half. The arithmetic is
  /// evaluated now so its operands and incoming carry are exactly those of
  /// the stopped instruction, but the resulting flags remain inside this
  /// operation until the write half has completed.
  public mutating func completeRead(_ value: UInt64, flags: UInt64) {
    let memory = value & X64MMIOReadOperation.mask(width)
    let arithmetic = X64MMIOReadOperation.arithmetic(
      kind, left: memory, right: operand, width: width,
      inputFlags: inputFlags, flags: flags)
    writeData = arithmetic.result
    completedFlags = arithmetic.flags
  }

  /// The second ordered device effect, nil if the read half has not been
  /// completed. Its datum is a computed arithmetic result, so it deliberately
  /// does not name the source register as though the raw register word were
  /// being stored.
  public func writeExit() -> ExitRecord? {
    guard let writeData else { return nil }
    return ExitRecord(
      reason: .mmio, address: address, width: width, write: true, data: writeData,
      registerIndex: x64MMIONoTargetRegister)
  }

  /// Retire the operation after the machine owner has accepted the write.
  /// The returned image is the complete architectural RFLAGS value. Nil is
  /// state-composition evidence that the read half was never completed.
  public mutating func finish() -> UInt64? {
    let flags = completedFlags
    writeData = nil
    completedFlags = nil
    return flags
  }
}
