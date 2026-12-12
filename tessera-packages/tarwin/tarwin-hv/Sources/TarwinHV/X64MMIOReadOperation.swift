/// Scalar x64 memory-read arithmetic decoded from the stopped vCPU's exact
/// faulting instruction. These instructions have one memory effect — the
/// read — but their architectural result is not a plain load of those bytes:
/// CMP writes only flags, and the memory-source ADD/OR/ADC/SBB/AND/SUB/XOR
/// forms write an arithmetic result to a register as well as flags. CRC32's
/// memory-source forms also write only their destination register, whose low
/// thirty-two bits are the incoming accumulator; the thirty-two-bit result
/// changes no flags. ADCX and ADOX write an addition result while replacing
/// only CF or OF respectively, and POPCNT writes a population count and its
/// exact flag image. The ordinary MMIO load completion cannot represent any
/// of those shapes. This type carries the non-memory operand captured when
/// the instruction faulted and applies the exact arithmetic when the machine
/// owner supplies the device bytes.
///
/// The decoder accepts the memory-source integer forms 0x02/0x03 through
/// 0x32/0x33 in the seven ALU families, CMP's register/memory forms
/// 0x38...0x3b, CMP's immediate forms 0x80, 0x81 and 0x83 with opcode
/// digit seven, the TEST register and immediate forms 0x84/0x85 and
/// 0xf6/0xf7 digit zero, the read-only BT forms 0x0f a3 and 0x0f ba
/// digit four, the truncated signed multiply forms IMUL register,memory
/// (0x0f af) and IMUL register,memory,immediate (0x69 and 0x6b), the
/// one-operand unsigned and signed multiplication forms MUL/IMUL of
/// 0xf6/0xf7 digits four and five, the unsigned and signed division forms
/// DIV/IDIV of digits six and seven, and the CRC32
/// memory,accumulator forms 0xf2 0x0f 0x38 0xf0/0xf1, the ADX memory-source
/// ADCX/ADOX forms 0x66/0xf3 0x0f 0x38 0xf6, the memory-source POPCNT
/// form 0xf3 0x0f 0xb8, the CMOVcc register,memory forms 0x0f 0x40
/// through 0x0f 0x4f, the bit scans 0x0f bc/0xbd — BSF and BSR plain,
/// TZCNT and LZCNT with the mandatory F3 byte — and the scalar BMI memory
/// forms: BMI1 ANDN, BLSI, BLSMSK, BLSR and BEXTR, plus
/// BMI2 BZHI, PDEP, PEXT, RORX, SARX, SHLX, SHRX and MULX. A conditional
/// move reads
/// its memory source whether or not the predicate holds — which is why
/// the access faulted at all — but writes its destination only when the
/// fault-time flag image satisfies the condition, and never changes a
/// status flag. A zero-source BSF or BSR likewise writes no destination.
/// MULX's two independent destination registers are exact fault-time
/// evidence: the fixed register word names its high-half ModRM destination,
/// while completion writes the low half to the VEX.vvvv destination first so
/// that equal destinations retire with the high half exactly as the
/// architecture requires. It does not
/// collapse memory-destination read-modify-write instructions into this
/// read-only shape. The one-operand MUL and IMUL forms write their
/// double-width AX or DX:AX register pair through the same completion
/// callback, so both architectural destination halves are exact fault-time
/// state. A DIV or IDIV whose supplied divisor or quotient shape raises #DE
/// never retires as an invented register write: `completeDivisionLoad`
/// reports that exact device-data-dependent fault instead, so the run path
/// can raise it at the stopped instruction with architectural ordering.
public enum X64MMIOArithmeticKind {
  case add, or, adc, sbb, and, sub, xor, cmp
  case test, bt
  case inc, dec, not, neg
  case bts, btr, btc
  case imul, mul, imulOne, div, idiv, crc32, adcx, adox, popcnt
  case cmov, bsf, bsr, tzcnt, lzcnt
  case andn, blsi, blsmsk, blsr, bextr, bzhi
  case pdep, pext, rorx, sarx, shlx, shrx, mulx
  case xadd, cmpxchg, cmpxchg8b
  case rol, ror, rcl, rcr, shl, shr, sar
}

/// The architectural outcome of completing a memory-source DIV or IDIV.
/// A faulting division performs no register write and does not step past the
/// instruction; the successful form's status flags are architecturally
/// undefined, so this composition deterministically preserves the completion
/// image exactly as it does for the other multiply-family undefined bits.
public enum X64MMIODivisionCompletion: Equatable {
  case completed(flags: UInt64)
  case divideError
}

public struct X64MMIOReadOperation {
  public let address: UInt64
  /// Bytes in the memory access: one, two, four or eight.
  public let width: UInt64
  public let instructionLength: UInt64
  /// Architectural ModRM order for a register target, or
  /// `x64MMIONoTargetRegister` for CMP and the other flag-only forms. A
  /// one-operand multiplication or division names RAX here because the
  /// fixed record has one register word; completion writes the architectural
  /// AX or DX:AX pair. MULX names its high-half ModRM destination here;
  /// completion writes its low-half VEX.vvvv destination as well.
  public let register: UInt64
  public let kind: X64MMIOArithmeticKind

  /// True when memory is the left arithmetic operand. That is possible only
  /// for `cmp r/m, r` and `cmp r/m, imm`; the register-destination ALU forms
  /// and `cmp r, r/m` all use memory as the right operand.
  private let memoryIsLeft: Bool
  /// The non-memory operand, captured at fault time. Most forms mask it to
  /// the access width; CRC32 instead captures the destination's low
  /// doubleword accumulator regardless of the memory source width, and byte
  /// division captures the whole sixteen-bit AX dividend rather than AL
  /// alone. A pending instruction cannot observe a later machine-owner
  /// register rewrite as a second operand fetch.
  private let operand: UInt64
  /// The destination register's complete image at fault time, used only to
  /// preserve the architectural bits a byte or word writeback does not own.
  private let originalRegister: UInt64
  /// Width of the destination-register writeback. This is the memory width
  /// for the ALU forms; CRC32 has a thirty-two-bit result in an r32 or r64
  /// destination even when its memory source is narrower or wider.
  private let outputWidth: UInt64
  /// RFLAGS at fault time. ADC and SBB consume its carry bit as an
  /// architectural input, ADCX consumes CF and ADOX consumes OF; for logical
  /// operations the otherwise undefined AF output deterministically preserves
  /// this input image.
  private let inputFlags: UInt64
  private let byteLane: UInt64
  /// The CMOVcc predicate nibble, the low four bits of opcodes 0x0f 0x40
  /// through 0x0f 0x4f. Zero for every other operation, which has no
  /// predicate to evaluate.
  private let cmovCondition: UInt8
  /// RDX at fault time for a word-or-wider one-operand multiply or divide.
  /// Multiplication needs the stopped upper bits only when a sixteen-bit
  /// writeback merges DX, while division also consumes the width-sized low
  /// half as the high dividend input; wider multiplication forms replace the
  /// whole architectural output width.
  private let originalPairedRegister: UInt64
  /// The independent low-half destination of MULX, or the no-target value
  /// for every operation with at most one variable register destination.
  /// Keeping the index rather than only its fault-time value is necessary
  /// because MULX never reads either destination as an input.
  private let pairedRegister: UInt64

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
    /// Presence of the operand-size byte and the most recent repeat-class
    /// byte. These are independent legacy prefix groups, so their relative
    /// order is not instruction evidence; in particular the sixteen-bit
    /// POPCNT and CRC32 forms carry both 0x66 and their mandatory repeat
    /// byte. For ADCX, ADOX, CRC32 and POPCNT these bytes are mandatory
    /// opcode evidence as well as their ordinary prefix effects.
    var prefix66 = false
    var repeatPrefix: UInt8 = 0
    // A REX byte is authority only when it immediately precedes the opcode.
    // An intervening legacy prefix cancels its width and register-extension
    // bits even though the byte remains part of the instruction length.
    var rexPresent = false
    var rexW = false
    var rexR = false
    /// Whether any REX byte occurred in the legacy-prefix region. REX's
    /// width/register effects can be cancelled by a following legacy byte,
    /// but its presence still makes a later VEX prefix contradictory: VEX
    /// replaces REX rather than composing with it.
    var rexBytePresent = false
    var opcodeEscape = false
    var opcodeMap38 = false
    var opcode: UInt8 = 0
    var haveOpcode = false
    /// Three-byte VEX prefix evidence for the BMI memory-source forms. The
    /// prefix itself selects the 0x0f 38 or 0x0f 3a opcode map, so those
    /// encodings carry no literal escape bytes after it.
    var vex = false
    var vexW = false
    var vexPP: UInt8 = 0
    var vexMap: UInt8 = 0
    var vexRext = false
    /// The decoded VEX.vvvv register number in architectural ModRM order.
    /// It is a source/control register of the RVM/RMV forms and the
    /// destination register of BLSI/BLSMSK/BLSR. In non-sixty-four-bit mode
    /// only its low three bits are architectural register evidence. RORX is
    /// different: its encoded field is reserved exactly rather than being a
    /// register, so the unmasked inverted field is retained separately.
    var vexRegister: UInt64 = 0
    var vexRegisterRaw: UInt64 = 0

    while !haveOpcode {
      guard let byte = nextByte() else { return nil }
      // No legacy prefix may intervene between 0x0f and its opcode byte.
      if opcodeEscape {
        // 0x0f 0x38 introduces the three-byte map; its third byte is the
        // operation. No legacy prefix may intervene in either escape position.
        if byte == 0x38 && !opcodeMap38 {
          opcodeMap38 = true
          continue
        }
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
        prefix66 = true
        rexPresent = false
      case 0x67:
        rexW = false
        rexR = false
        addressOverride = true
        rexPresent = false
      case 0xf2, 0xf3:
        // Repeat bytes have no string meaning on the ordinary integer
        // operations, where they remain exact length bytes. For the
        // prefix-sensitive forms they are mandatory opcode evidence instead.
        rexW = false
        rexR = false
        repeatPrefix = byte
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
        rexBytePresent = true
      case 0xc4 where !vex:
        // Three-byte VEX in the 0x0f 38 or 0x0f 3a map. L'L must be LZ for
        // every scalar BMI form; L=1 is architecturally invalid. The opcode
        // byte follows the two payload bytes directly rather than an 0x0f
        // escape byte, and the low two payload bits are the prefix class.
        // VEX replaces 0x66, F2, F3 and REX rather than composing with them;
        // only segment and address-size bytes may precede it. Any of those
        // replaced bytes in the prefix region is a byte stream the processor
        // would reject before the memory access, never MMIO evidence.
        // Outside sixty-four-bit mode C4 is also the legacy LES opcode. A
        // payload byte whose ModRM mode bits are not three belongs to that
        // memory-source segment-load instruction, never to VEX; those bytes
        // remain on the architectural escape path here because LES has two
        // independent destination registers. When the mode bits are three,
        // the register-extension bits themselves carry no non-64 meaning.
        guard let first = nextByte(), let second = nextByte(), let encoded = nextByte()
        else { return nil }
        let map = first & 0x1f
        guard map == 2 || map == 3, second & 4 == 0, !operandOverride, repeatPrefix == 0,
          !rexBytePresent, longMode || first & 0xc0 == 0xc0
        else { return nil }
        vex = true
        vexMap = map
        vexRext = longMode && first & 0x80 == 0
        vexW = second & 0x80 != 0
        vexPP = second & 3
        vexRegisterRaw = UInt64(((~second) >> 3) & 0xf)
        vexRegister = longMode ? vexRegisterRaw : vexRegisterRaw & 7
        rexPresent = false
        rexW = false
        rexR = false
        opcode = encoded
        haveOpcode = true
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
    var groupThree = false
    var operation: X64MMIOArithmeticKind

    if vex {
      // The scalar BMI memory-source forms. Their VEX map and prefix class
      // are opcode evidence, not optional performance hints: opcode 0xf7 is
      // BEXTR without a prefix class and one of the three flagless variable
      // shifts in each prefix class, while opcode 0xf5 similarly separates
      // BZHI from PDEP and PEXT. BLSI/BLSMSK/BLSR share opcode 0xf3; their
      // ModRM digit is validated below because it is an opcode extension.
      switch (vexMap, vexPP, opcode) {
      case (2, 0, 0xf2): operation = .andn
      case (2, 0, 0xf3): operation = .blsi
      case (2, 0, 0xf5): operation = .bzhi
      case (2, 0, 0xf7): operation = .bextr
      case (2, 3, 0xf5): operation = .pdep
      case (2, 2, 0xf5): operation = .pext
      case (2, 3, 0xf6): operation = .mulx
      case (3, 3, 0xf0): operation = .rorx
      case (2, 2, 0xf7): operation = .sarx
      case (2, 1, 0xf7): operation = .shlx
      case (2, 3, 0xf7): operation = .shrx
      default:
        // Every other VEX memory form is outside this scalar one-read
        // protocol.
        return nil
      }
    } else if opcodeEscape {
      if opcodeMap38 {
        switch opcode {
        case 0xf0, 0xf1:
          guard repeatPrefix == 0xf2 else { return nil }
          operation = .crc32
        case 0xf6:
          // ADCX and ADOX are alternative prefix-selected interpretations
          // of the same opcode. A stream carrying both selector classes is
          // contradictory rather than evidence for either one.
          if prefix66 && repeatPrefix == 0 {
            operation = .adcx
          } else if !prefix66 && repeatPrefix == 0xf3 {
            operation = .adox
          } else {
            return nil
          }
        default:
          return nil
        }
      } else {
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
        case 0xaf:
          operation = .imul
        case 0xb8:
          // POPCNT is this encoding only with its mandatory F3 prefix.
          guard repeatPrefix == 0xf3 else { return nil }
          operation = .popcnt
        case 0xbc, 0xbd:
          // Bit scans: BSF and BSF's reverse form BSR unprefixed, TZCNT
          // and LZCNT with the mandatory F3 byte. The prefixed forms are
          // exact separate operations on every processor this hypervisor
          // runs guests for, never a repetition of the unprefixed scan.
          if repeatPrefix == 0xf3 {
            operation = opcode == 0xbc ? .tzcnt : .lzcnt
          } else {
            operation = opcode == 0xbc ? .bsf : .bsr
          }
        case 0x40...0x4f:
          // CMOVcc register, memory. The opcode's low nibble is the
          // predicate; there is no byte form, so the access width is always
          // the operand width. No VEX or EVEX conditional move exists in
          // these integer maps, and repeat bytes are inert length bytes
          // rather than opcode evidence here.
          operation = .cmov
        default:
          return nil
        }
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
      case 0x69, 0x6b:
        operation = .imul
        usesRegisterOperand = false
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
        // TEST, MUL and IMUL share this group with operations this decoder
        // cannot represent. The digit selects the shape after ModRM is read;
        // only TEST carries an immediate.
        operation = .test
        memoryIsLeft = true
        writesRegister = false
        usesRegisterOperand = false
        groupThree = true
      default:
        return nil
      }
    }

    if vex {
      // BMI has no sixteen-bit form. Sixty-four-bit width exists only in
      // long mode with VEX.W1; in every other mode the architectural operand
      // is thirty-two bits and VEX.W carries no width meaning.
      accessWidth = longMode && vexW ? 8 : 4
    } else {
      switch opcode {
      case 0xf6 where opcodeMap38:
        // The 0x66 of ADCX is a mandatory opcode prefix, not a sixteen-bit
        // operand-size override. ADX is thirty-two-bit unless REX.W promotes it.
        accessWidth = rexW ? 8 : 4
      case 0x80, 0xf6:
        accessWidth = 1
      case 0x81, 0x83, 0xf7:
        accessWidth = operandWidth
      case 0xf0 where opcodeMap38:
        accessWidth = 1
      case 0xf1 where opcodeMap38:
        accessWidth = operandWidth
      default:
        accessWidth = opcodeEscape ? operandWidth : ((opcode & 1) == 0 ? 1 : operandWidth)
      }
    }
    // CRC32's byte memory form still has an r32/r64 destination: its ModRM
    // register field never names AH/CH/DH/BH the way a byte ALU destination
    // does. Every other byte memory-source form represented here does have a
    // byte register operand.
    byteRegisterOperand = accessWidth == 1 && operation != .crc32
    let outputWidth: UInt64 = operation == .crc32 ? (rexW ? 8 : 4) : accessWidth

    guard let modrm = nextByte() else { return nil }
    let mod = modrm >> 6
    guard mod != 3 else { return nil }
    let digit = UInt64((modrm >> 3) & 7)
    var registerIndex: UInt64 = 0
    var byteLane: UInt64 = 0
    if vex {
      byteLane = 0
      if operation == .blsi && opcode == 0xf3 {
        // The VM forms encode their destination in VEX.vvvv; the ModRM
        // register field is the opcode extension rather than a register.
        switch digit {
        case 1: operation = .blsr
        case 2: operation = .blsmsk
        case 3: operation = .blsi
        default: return nil
        }
        registerIndex = vexRegister
      } else {
        // RORX reserves VEX.vvvv as all ones in the encoding, which the
        // inverted field decode represents as zero in every bit. Unlike a
        // register-bearing field, the reserved high bit is not ignored in
        // non-64-bit modes. The RVM/RMV forms instead use the mode-effective
        // VEX.vvvv value as their source/control register and ModRM.reg as
        // their destination.
        if operation == .rorx {
          guard vexRegisterRaw == 0 else { return nil }
        }
        registerIndex = digit + (vexRext ? 8 : 0)
      }
    } else if groupThree {
      switch digit {
      case 0:
        operation = .test
      case 4:
        operation = .mul
        memoryIsLeft = false
        writesRegister = true
      case 5:
        operation = .imulOne
        memoryIsLeft = false
        writesRegister = true
      case 6:
        operation = .div
        memoryIsLeft = false
        writesRegister = true
      case 7:
        operation = .idiv
        memoryIsLeft = false
        writesRegister = true
      default:
        // NOT and NEG are memory read-modify-write operations owned by the
        // ordered-pair decoder, never this read-only shape.
        return nil
      }
    } else if let requiredDigit {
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
    if operation == .rorx {
      guard let count = nextByte() else { return nil }
      immediateOperand = UInt64(count)
    } else if !usesRegisterOperand && operation != .mul && operation != .imulOne
      && operation != .div && operation != .idiv
    {
      let immediateBytes: UInt64
      switch opcode {
      case 0x80, 0x83, 0xf6, 0xba, 0x6b:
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
    let originalPairedRegister: UInt64
    if usesRegisterOperand {
      let raw = readGPR(registerIndex)
      originalRegister = raw
      originalPairedRegister = 0
      if vex {
        switch operation {
        case .blsi, .blsmsk, .blsr:
          // Memory is the only arithmetic input of the VM forms.
          operand = 0
        case .rorx:
          operand = immediateOperand
        case .mulx:
          // EDX/RDX is the implicit multiplicand. Neither independent
          // destination is an arithmetic input, even when one aliases it.
          operand = readGPR(2) & Self.mask(accessWidth)
        default:
          // The VEX.vvvv source/control register is captured once here. A
          // machine-owner register rewrite while the device read is pending
          // cannot become a second operand fetch of the same instruction.
          operand = readGPR(vexRegister) & Self.mask(accessWidth)
        }
      } else if operation == .crc32 {
        // The accumulator input is always the destination's low doubleword,
        // independent of the source width or REX.W's destination width.
        operand = raw & 0xffff_ffff
      } else {
        operand = accessWidth == 1 && byteLane != 0 ? (raw >> 8) & 0xff : raw & Self.mask(accessWidth)
      }
    } else if operation == .mul || operation == .imulOne
      || operation == .div || operation == .idiv
    {
      // The multiplicand or low dividend is the implicit accumulator, never
      // an immediate or the ModRM digit. Capture both output registers before
      // the memory exit so a machine-owner rewrite cannot become part of the
      // same instruction's operand or writeback image. A byte product writes
      // only AX and has no paired DX input, while a byte division's dividend
      // is exactly the whole AX lane rather than AL alone.
      let raw = readGPR(0)
      originalRegister = raw
      originalPairedRegister = accessWidth == 1 ? 0 : readGPR(2)
      operand =
        accessWidth == 1 && (operation == .div || operation == .idiv)
        ? raw & 0xffff : raw & Self.mask(accessWidth)
    } else {
      originalRegister = 0
      originalPairedRegister = 0
      operand = immediateOperand
    }

    address = guestPhysicalAddress
    self.instructionLength = instructionLength
    self.memoryIsLeft = memoryIsLeft
    self.operand = operand
    self.originalRegister = originalRegister
    inputFlags = flags
    self.byteLane = byteLane
    cmovCondition = operation == .cmov ? opcode & 0xf : 0
    self.outputWidth = outputWidth
    self.originalPairedRegister = originalPairedRegister
    pairedRegister = operation == .mulx ? vexRegister : x64MMIONoTargetRegister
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
    let masked = result & Self.mask(outputWidth)
    if outputWidth == 8 { return masked }
    if outputWidth == 4 { return masked & 0xffff_ffff }
    if outputWidth == 2 { return (originalRegister & ~UInt64(0xffff)) | masked }
    let shift = byteLane * 8
    let laneMask = UInt64(0xff) << shift
    return (originalRegister & ~laneMask) | ((masked & 0xff) << shift)
  }

  /// The exact double-width product and flag image of the one-operand MUL
  /// and IMUL forms. CF and OF agree for each form: MUL sets them when the
  /// upper half is nonzero, IMUL when the upper half is not the sign
  /// extension of the lower half. The other status bits are architecturally
  /// undefined; as with the truncated multiply this composition preserves
  /// the completion image rather than inventing data-dependent values.
  private static func oneOperandMultiply(
    _ kind: X64MMIOArithmeticKind, multiplicand: UInt64, multiplier: UInt64,
    width: UInt64, flags: UInt64
  ) -> (low: UInt64, high: UInt64, flags: UInt64) {
    let mask = Self.mask(width)
    let bits = width * 8
    let sign = UInt64(1) << (bits - 1)
    let multiplicand = multiplicand & mask
    let multiplier = multiplier & mask
    let low: UInt64
    let high: UInt64
    let significantUpperHalf: Bool
    if kind == .mul {
      if width == 8 {
        let product = multiplicand.multipliedFullWidth(by: multiplier)
        low = product.low
        high = product.high
      } else {
        let product = multiplicand * multiplier
        low = product & mask
        high = (product >> bits) & mask
      }
      significantUpperHalf = high != 0
    } else {
      func signedOperand(_ value: UInt64) -> Int64 {
        if width == 8 { return Int64(bitPattern: value) }
        var wide = value & mask
        if wide & sign != 0 { wide |= ~mask }
        return Int64(bitPattern: wide)
      }
      if width == 8 {
        let product = signedOperand(multiplicand).multipliedFullWidth(
          by: signedOperand(multiplier))
        low = product.low
        high = UInt64(bitPattern: product.high)
        let extensionHigh: Int64 = low & sign != 0 ? -1 : 0
        significantUpperHalf = product.high != extensionHigh
      } else {
        let product = signedOperand(multiplicand) &* signedOperand(multiplier)
        let raw = UInt64(bitPattern: product)
        low = raw & mask
        high = (raw >> bits) & mask
        significantUpperHalf = signedOperand(low) != product
      }
    }
    let carryAndOverflow = UInt64(1) | UInt64(1) << 11
    var next = flags & ~carryAndOverflow
    if significantUpperHalf { next |= carryAndOverflow }
    return (low, high, next)
  }

  /// Write the architectural destination pair of a one-operand multiply.
  /// A byte product writes the whole AX lane; wider forms write the low half
  /// to the accumulator and the high half to its DX pair. Thirty-two-bit
  /// writes zero-extend both registers in sixty-four-bit mode exactly like
  /// every other dword register destination, while the sixteen-bit form
  /// merges AX and DX into their stopped images.
  private func writeMultiplyResult(
    low: UInt64, high: UInt64, writeGPR: (UInt64, UInt64) -> Void
  ) {
    if width == 1 {
      let ax = (low & 0xff) | ((high & 0xff) << 8)
      writeGPR(0, (originalRegister & ~UInt64(0xffff)) | ax)
      return
    }
    let lowWrite: UInt64
    let highWrite: UInt64
    if width == 8 {
      lowWrite = low
      highWrite = high
    } else if width == 4 {
      lowWrite = low & 0xffff_ffff
      highWrite = high & 0xffff_ffff
    } else {
      lowWrite = (originalRegister & ~UInt64(0xffff)) | (low & 0xffff)
      highWrite = (originalPairedRegister & ~UInt64(0xffff)) | (high & 0xffff)
    }
    writeGPR(0, lowWrite)
    writeGPR(2, highWrite)
  }

  /// Evaluate one integer ALU operation at `width` and produce both its
  /// width-masked result and the complete following RFLAGS image. `inputFlags`
  /// is the stopped image at instruction fetch time, so ADC and SBB cannot
  /// consume a carry bit rewritten while their memory exit was outstanding.
  static func arithmetic(
    _ kind: X64MMIOArithmeticKind, left: UInt64, right: UInt64, width: UInt64,
    inputFlags: UInt64, flags: UInt64
  ) -> (result: UInt64, flags: UInt64) {
    if kind == .andn || kind == .blsi || kind == .blsmsk || kind == .blsr
      || kind == .bextr || kind == .bzhi || kind == .pdep || kind == .pext
      || kind == .rorx || kind == .sarx || kind == .shlx || kind == .shrx
    {
      // The scalar BMI memory forms. `left` is the fault-time VEX.vvvv
      // source/control word (or RORX's immediate), while `right` is the
      // device memory datum. PDEP/PEXT use memory as their mask; the shifts
      // and RORX publish no flags at all. Where the architecture marks AF,
      // PF or SF undefined the composition deterministically preserves the
      // completion image rather than inventing data-dependent values, the
      // same publication rule as the legacy integer operations.
      let mask = Self.mask(width)
      let bits = width * 8
      let sign = UInt64(1) << (bits - 1)
      let memory = right & mask
      let operand = left & mask
      let result: UInt64
      switch kind {
      case .andn:
        result = ~operand & memory
      case .blsi:
        result = (0 &- memory) & memory
      case .blsmsk:
        result = (memory &- 1) ^ memory
      case .blsr:
        result = (memory &- 1) & memory
      case .bextr:
        let start = operand & 0xff
        let length = (operand >> 8) & 0xff
        if start < bits && length != 0 {
          let available = bits - start
          let taken = length < available ? length : available
          let takenMask = taken == 64 ? UInt64.max : (UInt64(1) << taken) - 1
          result = (memory >> start) & takenMask
        } else {
          result = 0
        }
      case .bzhi:
        let index = operand & 0xff
        if index < bits {
          result = index == 0 ? 0 : memory & ((UInt64(1) << index) - 1)
        } else {
          result = memory
        }
      case .pdep, .pext:
        var gathered: UInt64 = 0
        var compactIndex: UInt64 = 0
        var bitIndex: UInt64 = 0
        while bitIndex < bits {
          let maskBit = UInt64(1) << bitIndex
          if memory & maskBit != 0 {
            if kind == .pdep {
              if operand & (UInt64(1) << compactIndex) != 0 { gathered |= maskBit }
            } else if operand & maskBit != 0 {
              gathered |= UInt64(1) << compactIndex
            }
            compactIndex += 1
          }
          bitIndex += 1
        }
        result = gathered
      case .rorx:
        let count = operand & (bits - 1)
        result = count == 0 ? memory : ((memory >> count) | (memory << (bits - count))) & mask
      case .sarx:
        let count = operand & (bits - 1)
        var shifted = memory
        var remaining = count
        while remaining != 0 {
          shifted = (shifted >> 1) | (shifted & sign)
          remaining -= 1
        }
        result = shifted
      case .shlx:
        let count = operand & (bits - 1)
        result = (memory << count) & mask
      case .shrx:
        let count = operand & (bits - 1)
        result = memory >> count
      default:
        result = memory
      }

      let carryFlag = UInt64(1)
      let zeroFlag = UInt64(1) << 6
      let signFlag = UInt64(1) << 7
      let overflowFlag = UInt64(1) << 11
      var next = flags
      switch kind {
      case .andn:
        next &= ~(carryFlag | zeroFlag | signFlag | overflowFlag)
        if result == 0 { next |= zeroFlag }
        if result & sign != 0 { next |= signFlag }
      case .blsi, .blsr:
        next &= ~(carryFlag | zeroFlag | signFlag | overflowFlag)
        if result == 0 { next |= zeroFlag }
        if result & sign != 0 { next |= signFlag }
        if kind == .blsi ? memory != 0 : memory == 0 { next |= carryFlag }
      case .blsmsk:
        next &= ~(carryFlag | zeroFlag | signFlag | overflowFlag)
        if result & sign != 0 { next |= signFlag }
        if memory == 0 { next |= carryFlag }
      case .bextr:
        next &= ~(carryFlag | zeroFlag | overflowFlag)
        if result == 0 { next |= zeroFlag }
      case .bzhi:
        next &= ~(carryFlag | zeroFlag | signFlag | overflowFlag)
        if result == 0 { next |= zeroFlag }
        if result & sign != 0 { next |= signFlag }
        if (operand & 0xff) > bits - 1 { next |= carryFlag }
      default:
        break
      }
      return (result, next)
    }

    if kind == .mul || kind == .imulOne {
      let product = oneOperandMultiply(
        kind, multiplicand: left, multiplier: right, width: width, flags: flags)
      return (product.low, product.flags)
    }

    if kind == .mulx {
      // MULX's low half is the single scalar result representable in this
      // arithmetic image; `completeLoad` uses the same full product to write
      // the independent high half. No status flag is input or output.
      let product = oneOperandMultiply(
        .mul, multiplicand: left, multiplier: right, width: width, flags: flags)
      return (product.low, flags)
    }

    if kind == .crc32 {
      // CRC32C accumulation over the source operand's reflected bytes. Its
      // division polynomial is 0x11edc6f41; reflected byte-at-a-time feedback
      // with term 0x82f63b78 is the same remainder. The incoming accumulator
      // is the destination's low doubleword, source bytes are consumed
      // least-significant first, the result is always thirty-two bits and no
      // status flag changes.
      var crc = left & 0xffff_ffff
      let source = right & Self.mask(width)
      var byteIndex: UInt64 = 0
      while byteIndex < width {
        crc ^= (source >> (byteIndex * 8)) & 0xff
        var bitIndex = 0
        while bitIndex < 8 {
          let feedback = crc & 1 != 0
          crc >>= 1
          if feedback { crc ^= 0x82f6_3b78 }
          bitIndex += 1
        }
        byteIndex += 1
      }
      return (crc, flags)
    }

    if kind == .popcnt {
      // POPCNT's source is memory (`right` in this decoder's operand order).
      // Its count is exact at the access width; every status flag clears
      // except ZF, which alone reports whether the source was zero.
      let source = right & Self.mask(width)
      var count: UInt64 = 0
      var bitIndex: UInt64 = 0
      while bitIndex < width * 8 {
        if source & (UInt64(1) << bitIndex) != 0 { count += 1 }
        bitIndex += 1
      }
      let statusMask = UInt64(1) | UInt64(1) << 2 | UInt64(1) << 4 | UInt64(1) << 6
        | UInt64(1) << 7 | UInt64(1) << 11
      var next = flags & ~statusMask
      if source == 0 { next |= UInt64(1) << 6 }
      return (count, next)
    }

    if kind == .bsf || kind == .bsr || kind == .tzcnt || kind == .lzcnt {
      // The bit scans. Memory is the source (`right` in this decoder's
      // operand order); there is no second arithmetic input. BSF and TZCNT
      // count from the least significant bit, BSR and LZCNT from the most
      // significant. TZCNT and LZCNT are exact for every input: a zero
      // source counts the whole width, CF alone reports that zero source
      // and ZF reports a zero count. BSF and BSR set ZF on a zero source
      // and leave their destination unwritten — the register write is
      // suppressed in `completeLoad` — while every other status bit is
      // architecturally undefined for all four scans, so the composition
      // deterministically preserves the completion image rather than
      // inventing data-dependent values.
      let source = right & Self.mask(width)
      let bits = width * 8
      var result: UInt64 = 0
      if kind == .bsf || kind == .tzcnt {
        var index: UInt64 = 0
        var scan: UInt64 = bits
        while index < bits {
          if source & (UInt64(1) << index) != 0 {
            scan = index
            break
          }
          index += 1
        }
        result = scan
      } else {
        var index = bits
        var scan: UInt64 = bits
        while index > 0 {
          index -= 1
          if source & (UInt64(1) << index) != 0 {
            scan = kind == .bsr ? index : bits - 1 - index
            break
          }
        }
        result = scan
      }
      let carryFlag = UInt64(1)
      let zeroFlag = UInt64(1) << 6
      var next = flags
      switch kind {
      case .tzcnt, .lzcnt:
        if source == 0 { next |= carryFlag } else { next &= ~carryFlag }
        if result == 0 { next |= zeroFlag } else { next &= ~zeroFlag }
      default:
        if source == 0 { next |= zeroFlag } else { next &= ~zeroFlag }
      }
      return (result, next)
    }

    if kind == .adcx || kind == .adox {
      // ADX adds the destination, source and exactly one incoming carry-like
      // flag. ADCX publishes the unsigned carry in CF and leaves every other
      // flag untouched; ADOX publishes that same unsigned carry in OF and
      // leaves CF untouched. Neither instruction publishes signed overflow or
      // any zero/sign/parity evidence.
      let mask = Self.mask(width)
      let left = left & mask
      let right = right & mask
      let carryIn: UInt64 = kind == .adcx ? inputFlags & 1 : (inputFlags >> 11) & 1
      let result: UInt64
      let carryOut: Bool
      if width == 8 {
        result = left &+ right &+ carryIn
        carryOut = result < left || (carryIn != 0 && result == left)
      } else {
        let full = left + right + carryIn
        result = full & mask
        carryOut = full > mask
      }
      if kind == .adcx {
        return (result, carryOut ? flags | 1 : flags & ~UInt64(1))
      }
      let overflowFlag = UInt64(1) << 11
      return (result, carryOut ? flags | overflowFlag : flags & ~overflowFlag)
    }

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

    if kind == .imul {
      // The truncated signed multiply. Its result is the low half of the
      // exact signed product; CF and OF agree, set exactly when the exact
      // product does not fit the width's signed range. SF, ZF, AF and PF are
      // architecturally undefined: as with the logical operations' AF this
      // composition deterministically preserves the completion image rather
      // than inventing data-dependent values.
      let carryAndOverflow = UInt64(1) | UInt64(1) << 11
      func signExtendedOperand(_ value: UInt64) -> Int64 {
        if width == 8 { return Int64(bitPattern: value) }
        var wide = value & mask
        if wide & sign != 0 { wide |= ~mask }
        return Int64(bitPattern: wide)
      }
      let multiplicand = signExtendedOperand(left)
      let multiplier = signExtendedOperand(right)
      let truncated: UInt64
      let fits: Bool
      if width == 8 {
        let product = multiplicand.multipliedFullWidth(by: multiplier)
        truncated = product.low
        fits = product.high == Int64(bitPattern: product.low) >> 63
      } else {
        // Widths of four bytes or less multiply exactly in sixty-four bits.
        let product = multiplicand &* multiplier
        truncated = UInt64(bitPattern: product) & mask
        fits = signExtendedOperand(truncated) == product
      }
      var next = flags & ~carryAndOverflow
      if !fits { next |= carryAndOverflow }
      return (truncated, next)
    }

    switch kind {
    case .rol, .ror, .rcl, .rcr, .shl, .shr, .sar:
      // Rotate and shift arithmetic over the faulting memory cell. `right`
      // is the unmasked count captured at fault time; the architectural mask
      // is six bits only for a sixty-four-bit operand. A masked count of
      // zero performs no rotation and updates no flags, though the memory
      // effects of the instruction still complete. Where the architecture
      // leaves CF or OF undefined the composition publishes the exact
      // iterative evidence of the operation pseudocode for CF and preserves
      // the completion image's OF rather than inventing data-dependent
      // values, the same determinism contract as AF elsewhere here.
      let bits = width * 8
      let countMask: UInt64 = width == 8 ? 63 : 31
      let count = right & countMask
      if count == 0 { return (left, flags) }
      var value = left
      var carry = inputFlags & 1 != 0
      switch kind {
      case .rol:
        let turns = count % bits
        if turns != 0 {
          value = ((left << turns) | (left >> (bits - turns))) & mask
        }
        carry = value & 1 != 0
      case .ror:
        let turns = count % bits
        if turns != 0 {
          value = ((left >> turns) | (left << (bits - turns))) & mask
        }
        carry = value & sign != 0
      case .rcl:
        var turns = count % (bits + 1)
        var rotating = left
        var throughCarry = inputFlags & 1 != 0
        while turns != 0 {
          let out = rotating & sign != 0
          rotating = ((rotating << 1) & mask) | (throughCarry ? 1 : 0)
          throughCarry = out
          turns -= 1
        }
        value = rotating
        carry = throughCarry
      case .rcr:
        var turns = count % (bits + 1)
        var rotating = left
        var throughCarry = inputFlags & 1 != 0
        while turns != 0 {
          let out = rotating & 1 != 0
          rotating = (rotating >> 1) | (throughCarry ? sign : 0)
          throughCarry = out
          turns -= 1
        }
        value = rotating
        carry = throughCarry
      case .shl:
        var remaining = count
        var shifted = left
        var lastOut = inputFlags & 1 != 0
        while remaining != 0 {
          lastOut = shifted & sign != 0
          shifted = (shifted << 1) & mask
          remaining -= 1
        }
        value = shifted
        carry = lastOut
      case .shr:
        var remaining = count
        var shifted = left
        var lastOut = inputFlags & 1 != 0
        while remaining != 0 {
          lastOut = shifted & 1 != 0
          shifted >>= 1
          remaining -= 1
        }
        value = shifted
        carry = lastOut
      case .sar:
        var remaining = count
        var shifted = left
        var lastOut = inputFlags & 1 != 0
        while remaining != 0 {
          lastOut = shifted & 1 != 0
          shifted = (shifted >> 1) | (shifted & sign)
          remaining -= 1
        }
        value = shifted
        carry = lastOut
      default:
        value = left
      }
      var next = carry ? flags | 1 : flags & ~UInt64(1)
      if kind == .shl || kind == .shr || kind == .sar {
        // AF is undefined for the shifts; preserve the input bit. SF, ZF
        // and PF follow the architectural result.
        next = (next & ~(UInt64(1) << 4)) | (inputFlags & (UInt64(1) << 4))
        Self.applySZP(value, width: width, flags: &next)
      }
      if count == 1 {
        next &= ~(UInt64(1) << 11)
        let overflowed: Bool
        switch kind {
        case .shl, .rol, .rcl:
          // MSB of the result XOR the carry after the rotation.
          overflowed = (value & sign != 0) != carry
        case .shr:
          // MSB of the original operand.
          overflowed = left & sign != 0
        case .sar:
          overflowed = false
        case .ror:
          // The two most significant bits of the result differ.
          overflowed = (value & sign != 0) != (value & (sign >> 1) != 0)
        case .rcr:
          // MSB of the original operand XOR the original carry input: the
          // architecture fixes this bit before the rotation runs.
          overflowed = (left & sign != 0) != (inputFlags & 1 != 0)
        default:
          overflowed = false
        }
        if overflowed { next |= UInt64(1) << 11 }
      }
      return (value, next)
    default:
      break
    }

    switch kind {
    case .add, .adc, .xadd:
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
    case .cmp, .sub, .sbb, .cmpxchg:
      // CMPXCHG's flag result is exactly its accumulator comparison. The
      // conditional write data and accumulator writeback are decided by the
      // modify-operation state machine rather than by this shared subtraction.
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
    case .imul, .mul, .imulOne, .div, .idiv, .crc32, .adcx, .adox, .popcnt, .cmov, .bsf, .bsr, .tzcnt, .lzcnt, .andn, .blsi, .blsmsk, .blsr, .bextr, .bzhi, .pdep, .pext, .rorx, .sarx, .shlx, .shrx, .mulx, .rol, .ror, .rcl, .rcr, .shl, .shr, .sar, .cmpxchg8b:
      // These operations evaluate and publish in their own exact clauses
      // above and never reach the shared integer publication. CMPXCHG8B is
      // decoded only by the memory-destination state machine, whose compare
      // affects ZF alone; CRC32 has no flag result at all, and the ADX forms
      // publish their one carry-like flag in their own clauses.
      result = left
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
      case .add, .adc, .cmp, .sub, .sbb, .inc, .dec, .neg, .xadd, .cmpxchg:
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

  /// The CMOVcc predicate of the architectural condition-code table over
  /// the fault-time flag image: overflow, carry, zero, sign and parity bits
  /// in their architectural positions, with the signed conditions comparing
  /// SF against OF exactly as the opcode nibble orders them.
  private static func cmovConditionHolds(_ condition: UInt8, flags: UInt64) -> Bool {
    let carry = flags & 1 != 0
    let parity = flags & (UInt64(1) << 2) != 0
    let zero = flags & (UInt64(1) << 6) != 0
    let sign = flags & (UInt64(1) << 7) != 0
    let overflow = flags & (UInt64(1) << 11) != 0
    switch condition {
    case 0x0: return overflow
    case 0x1: return !overflow
    case 0x2: return carry
    case 0x3: return !carry
    case 0x4: return zero
    case 0x5: return !zero
    case 0x6: return carry || zero
    case 0x7: return !carry && !zero
    case 0x8: return sign
    case 0x9: return !sign
    case 0xa: return parity
    case 0xb: return !parity
    case 0xc: return sign != overflow
    case 0xd: return sign == overflow
    case 0xe: return zero || sign != overflow
    default: return !zero && sign == overflow
    }
  }

  /// Divide one double-width unsigned dividend by the width-sized divisor.
  /// The nil answer is exactly quotient overflow or division by zero. For
  /// the sixty-four-bit form Swift's full-width division supplies the same
  /// truncating 128-by-64 quotient/remainder pair once its representability
  /// precondition has been proven architecturally.
  private static func unsignedDivisionParts(
    dividendHigh: UInt64, dividendLow: UInt64, divisor: UInt64, width: UInt64
  ) -> (quotient: UInt64, remainder: UInt64)? {
    let mask = Self.mask(width)
    let divisor = divisor & mask
    guard divisor != 0 else { return nil }
    if width == 8 {
      // If the high half is not below the divisor the quotient is at least
      // 2^64 and therefore outside the architectural qword destination.
      guard dividendHigh < divisor else { return nil }
      let divided = divisor.dividingFullWidth((high: dividendHigh, low: dividendLow))
      return (divided.quotient, divided.remainder)
    }
    let bits = width * 8
    let dividend = width == 1 ? dividendLow : (dividendHigh << bits) | dividendLow
    let quotient = dividend / divisor
    guard quotient <= mask else { return nil }
    return (quotient, dividend % divisor)
  }

  /// The magnitude of a two's-complement width-sized value, together with
  /// its sign. Magnitude arithmetic stays in wrapped unsigned words so the
  /// minimum negative encoding has an exact positive magnitude even at the
  /// sixty-four-bit boundary.
  private static func signedMagnitude(_ value: UInt64, bits: UInt64) -> (negative: Bool, magnitude: UInt64) {
    let mask = bits == 64 ? UInt64.max : (UInt64(1) << bits) - 1
    let sign = UInt64(1) << (bits - 1)
    let negative = value & sign != 0
    return (negative, negative ? ((~value &+ 1) & mask) : value & mask)
  }

  /// Divide one signed double-width dividend by the signed width-sized
  /// divisor using truncation toward zero. The sign/magnitude form is exact
  /// at every width and avoids the native signed-division overflow trap:
  /// magnitudes divide unsigned, then the architectural signs are reapplied
  /// to quotient and remainder. The remainder carries the dividend's sign.
  private static func signedDivisionParts(
    dividendHigh: UInt64, dividendLow: UInt64, divisor: UInt64, width: UInt64
  ) -> (quotient: UInt64, remainder: UInt64)? {
    let mask = Self.mask(width)
    let bits = width * 8
    let divisorSign = signedMagnitude(divisor & mask, bits: bits)
    guard divisorSign.magnitude != 0 else { return nil }

    let dividendNegative: Bool
    let magnitudeHigh: UInt64
    let magnitudeLow: UInt64
    if width == 8 {
      // DX:AX forms wider than a byte are a 2n-bit two's-complement pair.
      // At qword width that pair is exactly 128 bits, so its negation may
      // carry out of the low word into the high word.
      dividendNegative = dividendHigh & (UInt64(1) << 63) != 0
      if dividendNegative {
        magnitudeLow = ~dividendLow &+ 1
        magnitudeHigh = ~dividendHigh &+ (magnitudeLow == 0 ? 1 : 0)
      } else {
        magnitudeLow = dividendLow
        magnitudeHigh = dividendHigh
      }
    } else {
      let totalBits = width * 16
      let totalMask = totalBits == 64 ? UInt64.max : (UInt64(1) << totalBits) - 1
      let combined = width == 1 ? dividendLow : (dividendHigh << bits) | dividendLow
      let totalSign = UInt64(1) << (totalBits - 1)
      dividendNegative = combined & totalSign != 0
      magnitudeLow = dividendNegative ? ((~combined &+ 1) & totalMask) : combined
      magnitudeHigh = 0
    }

    let divided: (quotient: UInt64, remainder: UInt64)
    if magnitudeHigh == 0 {
      divided = (
        magnitudeLow / divisorSign.magnitude,
        magnitudeLow % divisorSign.magnitude
      )
    } else {
      // A quotient whose high dividend half reaches the divisor is at least
      // 2^64 before sign is considered and cannot fit any signed qword form.
      guard magnitudeHigh < divisorSign.magnitude else { return nil }
      divided = divisorSign.magnitude.dividingFullWidth(
        (high: magnitudeHigh, low: magnitudeLow))
    }

    let negativeQuotient = dividendNegative != divisorSign.negative
    let positiveLimit = UInt64(1) << (bits - 1)
    // Magnitude 2^(n-1) is representable only as the negative quotient
    // INT_MIN. A larger magnitude, or that magnitude with a positive sign,
    // is the architectural quotient-overflow #DE.
    guard divided.quotient < positiveLimit
      || divided.quotient == positiveLimit && negativeQuotient
    else { return nil }
    let quotient = negativeQuotient ? (0 &- divided.quotient) & mask : divided.quotient & mask
    let remainder = dividendNegative ? (0 &- divided.remainder) & mask : divided.remainder & mask
    return (quotient, remainder)
  }

  /// Write quotient and remainder of a successful one-operand division. The
  /// byte form replaces the whole AX lane with quotient in AL and remainder
  /// in AH; wider forms write accumulator and DX lanes with the same merge
  /// and zero-extension rules as their multiplication counterparts.
  private func writeDivisionResult(
    quotient: UInt64, remainder: UInt64, writeGPR: (UInt64, UInt64) -> Void
  ) {
    if width == 1 {
      let ax = (quotient & 0xff) | ((remainder & 0xff) << 8)
      writeGPR(0, (originalRegister & ~UInt64(0xffff)) | ax)
      return
    }
    let quotientWrite: UInt64
    let remainderWrite: UInt64
    if width == 8 {
      quotientWrite = quotient
      remainderWrite = remainder
    } else if width == 4 {
      quotientWrite = quotient & 0xffff_ffff
      remainderWrite = remainder & 0xffff_ffff
    } else {
      quotientWrite = (originalRegister & ~UInt64(0xffff)) | (quotient & 0xffff)
      remainderWrite = (originalPairedRegister & ~UInt64(0xffff)) | (remainder & 0xffff)
    }
    writeGPR(0, quotientWrite)
    writeGPR(2, remainderWrite)
  }

  /// Complete one memory-source DIV or IDIV exactly. The machine owner's
  /// read has already happened architecturally; whether the instruction then
  /// raises #DE depends on those supplied bytes. On `.divideError` no register
  /// write is made and the run path must raise vector zero at the unchanged
  /// program counter rather than stepping. On success the writes are one
  /// retirement and the otherwise undefined status flags preserve the input
  /// completion image deterministically.
  public func completeDivisionLoad(
    _ value: UInt64, flags: UInt64, writeGPR: (UInt64, UInt64) -> Void
  ) -> X64MMIODivisionCompletion? {
    guard kind == .div || kind == .idiv else { return nil }
    let mask = Self.mask(width)
    let divisor = value & mask
    let high = width == 1 ? 0 : originalPairedRegister & mask
    let divided =
      kind == .div
      ? Self.unsignedDivisionParts(
        dividendHigh: high, dividendLow: operand, divisor: divisor, width: width)
      : Self.signedDivisionParts(
        dividendHigh: high, dividendLow: operand, divisor: divisor, width: width)
    guard let divided else { return .divideError }
    writeDivisionResult(
      quotient: divided.quotient, remainder: divided.remainder, writeGPR: writeGPR)
    return .completed(flags: flags)
  }

  /// Apply the supplied memory bytes and invoke `writeGPR` for the register
  ///-destination forms. The returned value is the complete stopped RFLAGS
  /// image after the instruction. DIV and IDIV are intentionally inert in
  /// this older shape because only `completeDivisionLoad` can represent
  /// their device-data-dependent #DE outcome.
  public func completeLoad(
    _ value: UInt64, flags: UInt64, writeGPR: (UInt64, UInt64) -> Void
  ) -> UInt64 {
    let mask = Self.mask(width)
    let memory = value & mask
    if kind == .div || kind == .idiv {
      // Division completion is distinguished by its possible #DE outcome and
      // must use `completeDivisionLoad`. This older flags-only shape cannot
      // carry that evidence; treating the divisor as an ALU result would be
      // an invented retirement, so it writes nothing here.
      return flags
    }
    if kind == .mul || kind == .imulOne {
      // Memory is the multiplier and the accumulator captured at fault time
      // is the multiplicand. The pair writes are one instruction retirement:
      // no ordinary single-register writeback shape is involved.
      let product = Self.oneOperandMultiply(
        kind, multiplicand: operand, multiplier: memory, width: width, flags: flags)
      writeMultiplyResult(low: product.low, high: product.high, writeGPR: writeGPR)
      return product.flags
    }
    if kind == .mulx {
      // Memory is the multiplier and EDX/RDX captured at fault time is the
      // multiplicand. The low half retires in the VEX.vvvv destination and
      // the high half in the ModRM destination. This write order is
      // architectural, not incidental: when both operands name the same
      // register that register contains the high half. Thirty-two-bit halves
      // zero-extend their independent destinations in sixty-four-bit mode.
      let product = Self.oneOperandMultiply(
        .mul, multiplicand: operand, multiplier: memory, width: width, flags: flags)
      let lowWrite = width == 4 ? product.low & 0xffff_ffff : product.low
      let highWrite = width == 4 ? product.high & 0xffff_ffff : product.high
      writeGPR(pairedRegister, lowWrite)
      writeGPR(register, highWrite)
      return flags
    }
    if kind == .cmov {
      // The memory read is unconditional, but the destination write is the
      // predicate's only effect and a false predicate writes nothing at
      // all: in particular the upper half of a thirty-two-bit destination
      // is not zeroed, because no write occurs. No status flag changes for
      // either outcome. The predicate evaluates against the stopped image
      // captured when the instruction faulted, never against a flag image
      // rewritten while its memory exit was outstanding.
      if Self.cmovConditionHolds(cmovCondition, flags: inputFlags) {
        writeGPR(register, registerWriteback(memory))
      }
      return flags
    }
    let arithmetic = Self.arithmetic(
      kind, left: memoryIsLeft ? memory : operand, right: memoryIsLeft ? operand : memory,
      width: width, inputFlags: inputFlags, flags: flags)
    // BSF and BSR write no destination at all for a zero source: the
    // architecture leaves that output undefined, and the one behavior every
    // processor agrees on is that the register keeps its previous value.
    // TZCNT and LZCNT instead write their exact full-width count.
    let scanSuppressed = (kind == .bsf || kind == .bsr) && memory == 0
    if register != x64MMIONoTargetRegister && !scanSuppressed {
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
/// their group-one immediate forms, the unary INC/DEC/NOT/NEG groups, the
/// BTS/BTR/BTC memory bit-string forms, the group-two ROL/ROR/RCL/RCR/
/// SHL/SHR/SAR shift and rotate forms, XADD memory,register, CMPXCHG
/// memory,register and CMPXCHG8B. CMPXCHG's write data is conditional but
/// the write cycle itself is not: equality writes the replacement operand,
/// while inequality writes the supplied memory bytes back and retires them
/// in the accumulator. CMPXCHG8B has the same unconditional write cycle for
/// its EDX:EAX comparison and ECX:EBX replacement pair, and affects ZF alone.
/// That writeback is an observable device effect even though ordinary memory
/// would be unchanged. CMPXCHG16B is not represented: its sixteen-byte effects
/// cannot travel in this scalar operation protocol. XCHG is not represented:
/// a memory XCHG is implicitly atomic even without a LOCK prefix, and
/// independent device transactions cannot supply that atomicity. LOCK is
/// deliberately refused for the same reason:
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
  /// The architectural register target that can receive the original memory
  /// bytes: XADD's explicit register in ModRM order, CMPXCHG's implicit
  /// accumulator after an unequal comparison or `x64MMIONoTargetRegister`
  /// for every other operation, whose register operand is a pure input.
  /// CMPXCHG8B's accumulator is a register pair handled directly by `finish`.
  private let writebackRegister: UInt64
  private let originalRegister: UInt64
  private let byteLane: UInt64
  private var writeData: UInt64?
  private var completedFlags: UInt64?
  /// The memory bytes the machine owner supplied, retained for XADD's
  /// register writeback or a failing compare-exchange accumulator writeback
  /// until the instruction retires.
  private var memoryInput: UInt64?
  /// CMPXCHG's accumulator lane, or CMPXCHG8B's packed EDX:EAX pair,
  /// captured at fault time. Zero for every other operation, whose
  /// arithmetic has no third input.
  private let accumulator: UInt64
  /// True when the original memory bytes must retire into architectural
  /// registers: XADD always, either compare-exchange form only after an
  /// unequal comparison.
  private var writebackMemory = false

  /// Decode one EPT/NPT data violation caused by a memory-destination ALU
  /// instruction. Hardware access bits differ in whether a read-modify-write
  /// is reported as a write or as both a read and a write; the exact opcode
  /// is the authority that both effects exist. The decoder therefore requires
  /// the write bit and accepts either value of the read bit, while retaining
  /// the same exact length and registered-device evidence as the scalar MOV
  /// decoder. CMPXCHG needs no exception: the architecture performs the
  /// destination write even when the comparison fails, writing the original
  /// bytes back. It is valid only for device ownership in which neither half
  /// of the access has already completed.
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
    var shiftGroup = false
    var operation: X64MMIOArithmeticKind
    if opcodeEscape {
      switch opcode {
      case 0xab: operation = .bts
      case 0xb3: operation = .btr
      case 0xbb: operation = .btc
      case 0xc0, 0xc1:
        // XADD memory,register: the register operand is the addend, and the
        // original memory value is the register's architectural result. Its
        // arithmetic is exactly addition without a carry input.
        operation = .xadd
      case 0xb0, 0xb1:
        // CMPXCHG memory,register. The register operand is the replacement
        // data; the implicit accumulator is captured after validation.
        operation = .cmpxchg
      case 0xc7:
        // CMPXCHG8B has no ModRM register operand: the digit selects group
        // one and the architectural register pairs are implicit.
        usesRegisterOperand = false
        operation = .cmpxchg8b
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
      case 0xc0, 0xc1, 0xd0, 0xd1, 0xd2, 0xd3:
        // Group-two memory shift and rotate forms. The count is an
        // immediate byte, the constant one or CL; it is not a register
        // operand of the ModRM digit and is resolved after validation.
        usesRegisterOperand = false
        shiftGroup = true
        operation = .shl
      default:
        return nil
      }
    }

    let accessWidth: UInt64
    if opcodeEscape {
      if opcode == 0xc0 || opcode == 0xb0 {
        accessWidth = 1
      } else if opcode == 0xc7 {
        accessWidth = 8
      } else {
        accessWidth = operandWidth
      }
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
    } else if shiftGroup {
      switch digit {
      case 0: operation = .rol
      case 1: operation = .ror
      case 2: operation = .rcl
      case 3: operation = .rcr
      case 4: operation = .shl
      case 5: operation = .shr
      case 7: operation = .sar
      default:
        // Digit six has no architectural definition. What hardware makes
        // of it is not evidence this composition may extend, so it remains
        // on the architectural escape path.
        return nil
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

    if operation == .cmpxchg8b {
      // Group digit one is CMPXCHG8B. REX.W promotes the same encoding to
      // the sixteen-byte form, whose two independent scalar write data words
      // cannot be one honest ordered device effect in this protocol.
      guard digit == 1, !(longMode && rexW) else { return nil }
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

    let shiftImmediate = shiftGroup && (opcode == 0xc0 || opcode == 0xc1)
    var immediateOperand: UInt64 = 0
    if immediateGroup || shiftImmediate {
      let immediateBytes: UInt64
      switch opcode {
      case 0x80, 0x83, 0xba, 0xc0, 0xc1:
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
    let rawRegister = usesRegisterOperand ? readGPR(registerIndex) : 0
    if usesRegisterOperand {
      operand = accessWidth == 1 && byteLane != 0 ? (rawRegister >> 8) & 0xff : rawRegister & X64MMIOReadOperation.mask(accessWidth)
    } else if operation == .cmpxchg8b {
      // ECX:EBX is the replacement pair, high half first architecturally
      // but packed here in the little-endian scalar order of the m64 datum.
      operand = (readGPR(3) & 0xffff_ffff) | ((readGPR(1) & 0xffff_ffff) << 32)
    } else if immediateGroup || shiftImmediate {
      operand = immediateOperand
    } else if shiftGroup {
      // The by-one forms carry their constant count; the CL forms capture
      // the low byte of RCX at fault time exactly like any other non-memory
      // operand, so a machine-owner register rewrite cannot become a second
      // count fetch of the pending instruction.
      operand = opcode == 0xd0 || opcode == 0xd1 ? 1 : readGPR(1) & 0xff
    } else {
      operand = 0
    }

    address = guestPhysicalAddress
    self.instructionLength = instructionLength
    self.operand = operand
    inputFlags = flags
    kind = operation
    if operation == .xadd {
      writebackRegister = registerIndex
      originalRegister = rawRegister
      self.byteLane = byteLane
      accumulator = 0
    } else if operation == .cmpxchg {
      // The architectural writeback target of a failed comparison is the
      // accumulator, never the replacement-data register. Byte comparisons
      // always use AL rather than a legacy high-byte lane.
      writebackRegister = 0
      originalRegister = readGPR(0)
      self.byteLane = 0
      accumulator = originalRegister & X64MMIOReadOperation.mask(accessWidth)
    } else if operation == .cmpxchg8b {
      // EDX:EAX is the accumulator pair in the same little-endian packing
      // as the faulting m64 cell. Register writeback is a pair and is
      // handled directly by `finish`, not by the single-register fields.
      writebackRegister = x64MMIONoTargetRegister
      originalRegister = 0
      self.byteLane = 0
      accumulator = (readGPR(0) & 0xffff_ffff) | ((readGPR(2) & 0xffff_ffff) << 32)
    } else {
      writebackRegister = x64MMIONoTargetRegister
      originalRegister = 0
      self.byteLane = 0
      accumulator = 0
    }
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
    if kind == .cmpxchg {
      let comparison = X64MMIOReadOperation.arithmetic(
        .cmp, left: accumulator, right: memory, width: width,
        inputFlags: inputFlags, flags: flags)
      let equal = memory == accumulator
      writeData = equal ? operand : memory
      completedFlags = comparison.flags
      memoryInput = memory
      writebackMemory = !equal
      return
    }
    if kind == .cmpxchg8b {
      let equal = memory == accumulator
      writeData = equal ? operand : memory
      // CMPXCHG8B alters ZF alone; every other status flag keeps the
      // completion image exactly.
      completedFlags = equal ? flags | 0x40 : flags & ~UInt64(0x40)
      memoryInput = memory
      writebackMemory = !equal
      return
    }
    let arithmetic = X64MMIOReadOperation.arithmetic(
      kind, left: memory, right: operand, width: width,
      inputFlags: inputFlags, flags: flags)
    writeData = arithmetic.result
    completedFlags = arithmetic.flags
    memoryInput = memory
    writebackMemory = kind == .xadd
  }

  /// The second ordered device effect, nil only if the read half has not
  /// been completed. Its datum is a computed arithmetic result, CMPXCHG's
  /// captured replacement word or the original bytes written back by a failed
  /// CMPXCHG, so it deliberately does not name the source register as though
  /// the raw register word were being stored.
  public func writeExit() -> ExitRecord? {
    guard let writeData else { return nil }
    return ExitRecord(
      reason: .mmio, address: address, width: width, write: true, data: writeData,
      registerIndex: x64MMIONoTargetRegister)
  }

  /// Retire the operation after the machine owner has accepted the write.
  /// XADD's register target, CMPXCHG's failing accumulator and CMPXCHG8B's
  /// failing EDX:EAX pair receive the original memory bytes through
  /// `writeGPR` with the width's exact lane semantics: a four-byte write
  /// zeroes the upper half of the register, narrower forms merge their lane
  /// of the stopped image and CMPXCHG8B writes its two dwords separately.
  /// The returned image is the complete architectural RFLAGS value. Nil is
  /// state-composition evidence that the read half was never completed.
  public mutating func finish(writeGPR: (UInt64, UInt64) -> Void) -> UInt64? {
    let flags = completedFlags
    if kind == .cmpxchg8b, writebackMemory, let memory = memoryInput {
      // A failed comparison retires the low and high dwords into EAX and
      // EDX respectively. As with the other scalar writebacks, each dword
      // register write is zero-extended in the kernel's architectural image.
      writeGPR(0, memory & 0xffff_ffff)
      writeGPR(2, (memory >> 32) & 0xffff_ffff)
    } else if writebackMemory, writebackRegister != x64MMIONoTargetRegister,
      let memory = memoryInput
    {
      let writeback: UInt64
      if width == 8 {
        writeback = memory
      } else if width == 4 {
        writeback = memory & 0xffff_ffff
      } else if width == 2 {
        writeback = (originalRegister & ~UInt64(0xffff)) | (memory & 0xffff)
      } else {
        let shift = byteLane * 8
        let laneMask = UInt64(0xff) << shift
        writeback = (originalRegister & ~laneMask) | ((memory & 0xff) << shift)
      }
      writeGPR(writebackRegister, writeback)
    }
    writeData = nil
    completedFlags = nil
    memoryInput = nil
    writebackMemory = false
    return flags
  }

  /// The no-writeback retirement convenience. XADD and a failed CMPXCHG or
  /// CMPXCHG8B retired through this form silently drop their architectural
  /// register results, so compositions that can decode them must use the
  /// closure form.
  public mutating func finish() -> UInt64? {
    finish { _, _ in }
  }
}
