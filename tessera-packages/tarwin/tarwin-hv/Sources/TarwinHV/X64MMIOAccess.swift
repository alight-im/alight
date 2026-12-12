/// Scalar and vector x64 MOV-family MMIO decoded from the stopped vCPU's
/// exact faulting instruction. The caller owns the halted CPU and supplies an
/// instruction fetch that is both translation-checked and nonfaulting; bytes
/// are requested by offset from the instruction start. Unsupported or
/// inconsistent decode never becomes an MMIO effect: it remains a guest
/// exception for the VMM's architectural escape path.
///
/// VMX supplies the access kind and faulting guest-physical address, but not
/// the operand width or register. Width, immediate data and target ownership
/// therefore come only from the exact instruction encoding. Read-modify-write
/// instructions are deliberately not represented as one exit: a single
/// direction/data tuple cannot express their two ordered MMIO effects.
///
/// Vector memory moves (the SSE legacy encodings and their VEX forms of
/// MOVUPS/UPD/SS/SD, MOVAPS/APD, MOVDQA/DQU, MOVD/MOVQ, LDDQU and the
/// low/high half moves, the unmasked EVEX memory forms of MOVSS/MOVSD,
/// MOVD/MOVQ and AVX512-FP16 VMOVSH/VMOVW, the contiguous
/// MOVSLDUP/MOVSHDUP/MOVDDUP
/// duplicating loads, the packed PMOVSX/PMOVZX widening loads and unmasked
/// EVEX VPMOV narrowing stores, the VEX/EVEX scalar and tiled broadcast
/// loads, the VEX and unmasked EVEX 128/256-bit lane insertion loads and
/// extraction stores of the VINSERTF/I and VEXTRACTF/I families, plus
/// the contiguous non-temporal
/// MOVNTPS/MOVNTPD/MOVNTDQ stores and MOVNTDQA loads) are
/// single memory effects of width 1, 2, 4, 8, 16, 32 or 64 bytes whose
/// target is an XMM/YMM/ZMM register, reported as `register` values of
/// `x64MMIOVectorRegisterBase + index`. A vector access never carries its
/// data in the exit record's scalar data word: the exact bytes flow through
/// the vCPU's vector-state register set (the standard-format XSAVE image,
/// set 6), which the stopped vCPU exposes whole. For a store the VMM reads
/// the bytes there; for a load it merges the device data there itself with
/// `completeVectorLoad`'s exact lane semantics and the kernel only steps past
/// the instruction, the same division of labour as a string port transfer.
/// `X64VectorState.vectorLaneByteRange` names where each lane lives in that
/// standard-format image.
/// Unmasked EVEX whole-image encodings and fixed-width half stores are
/// accepted in the same contract. VEX/EVEX half loads expose their exact
/// vvvv merge-source vector register through `vectorMergeRegister`; legacy
/// half loads instead preserve the untouched lane of their target.
/// Masked EVEX forms are still refused: their inactive elements make the
/// architectural memory effects sparse, and one contiguous exit record cannot
/// represent that without reading or writing device bytes hardware never
/// touched. MMX forms and the arithmetic shuffling loads are likewise no
/// plain move or duplication of one contiguous memory effect into one register
/// lane image.
public let x64MMIONoTargetRegister = UInt64.max

/// `register` values at or above this base name XMM/YMM/ZMM vector registers
/// rather than GPRs: GPRs end at 15, so the two namespaces cannot collide.
public let x64MMIOVectorRegisterBase = UInt64(16)

public struct X64MMIOAccess {
  public let address: UInt64
  /// Bytes in the memory access, not necessarily the destination register width.
  public let width: UInt64
  public let write: Bool
  /// Architectural ModRM order: RAX, RCX, RDX, RBX, RSP, RBP, RSI, RDI, R8...R15.
  /// Immediate stores have no register operand and use x64MMIONoTargetRegister.
  public let register: UInt64
  public let instructionLength: UInt64

  /// True when `register` names a vector register rather than a GPR.
  public let vector: Bool
  /// The vector register whose lanes a VEX/EVEX merge-form load combines
  /// with its memory bytes: a half-load's other XMM lane, or every lane of
  /// a lane insertion outside the inserted lane group. It is in the same
  /// `x64MMIOVectorRegisterBase` namespace as `register`; scalar accesses,
  /// vector accesses without a merge operand and legacy half-loads use
  /// `x64MMIONoTargetRegister`.
  public let vectorMergeRegister: UInt64

  private let outputWidth: UInt64
  private let signExtend: Bool
  /// True for MOVBE, whose memory bytes are byte-reversed in the register
  /// operand in both directions. Other scalar moves copy their bytes in order.
  private let byteReverse: Bool
  private let byteLane: UInt64
  private let immediate: UInt64?
  private let originalRegister: UInt64
  /// Vector writeback shape: 0 none (scalar), 1 whole lanes zero-padded to
  /// the XMM width (or the full maximum vector length for a VEX/EVEX
  /// encoding), 2 only the low lane, 3 only the high lane (the half moves),
  /// 4 even single-precision lanes duplicated into both lane halves, 5 the
  /// same duplication from odd lanes and 6 every source double-precision
  /// lane duplicated into two adjacent lanes. Shapes 7, 8 and 9 broadcast
  /// one byte, word or doubleword across every lane; shape 10 repeats the
  /// contiguous whole-lane tile of the memory access across the destination.
  /// Shapes 11 through 16 are the six sign-extending packed moves and 17
  /// through 22 the same six input/output width pairs zero-extending.
  /// Shapes 23 through 28 are the same width pairs as truncating packed
  /// narrowing stores, 29 through 34 with signed saturation and 35 through
  /// 40 with unsigned saturation. Shapes 41 through 44 insert one contiguous
  /// 128-bit memory image at lane pair zero through three of the merge
  /// result; shapes 45 through 48 extract lane pair zero through three into
  /// the two contiguous memory lanes of a store. Shapes 49 and 50 insert a
  /// contiguous 256-bit image into the low or high ZMM half, and shapes 51
  /// and 52 extract one such half into four contiguous memory lanes.
  private let vectorShape: UInt8
  /// True for a VEX or EVEX encoding, whose load zeroes every lane to the
  /// machine's maximum vector length rather than only the XMM lanes.
  private let vexEncoding: Bool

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
    // A REX byte is authority only when it immediately precedes the opcode.
    // An intervening legacy prefix cancels its width and register-extension
    // bits even though the byte remains part of the instruction length.
    var rexPresent = false
    var rexW = false
    var rexR = false
    /// The most recent 0x66, 0xf2 or 0xf3 prefix byte of a legacy encoding.
    /// For the vector opcodes that byte is the mandatory-prefix evidence.
    var mandatory: UInt8 = 0
    /// Whether any repeat-class byte is present, independent of the
    /// operand-size byte. Prefix order across those distinct legacy groups
    /// is not instruction evidence, so scalar MOVBE cannot let a later 0x66
    /// hide the F2 that names CRC32 or the F3 that makes it invalid.
    var repeatBytePresent = false
    var vex = false
    var vexL = false
    var vexW = false
    /// The VEX/EVEX prefix-class field: 0 none, 1 is 0x66, 2 is 0xf3,
    /// 3 is 0xf2.
    var vexPP: UInt8 = 0
    var vexRext = false
    /// The raw four-bit inverted VEX/EVEX vvvv field. It is architectural
    /// register evidence for the two-operand merge form of a VEX/EVEX half
    /// load and reserved ones for every other memory move represented here.
    var vvvvField: UInt8 = 0
    /// EVEX's active-low fifth vvvv bit. Value zero extends the merge-source
    /// vector register number into XMM16...XMM31; in a reserved-vvvv form it
    /// must instead remain one.
    var evexVPrimeOne = true
    /// The opcode byte of a VEX or EVEX encoding, which names its instruction
    /// in the prefix-selected map directly rather than after a 0x0f escape
    /// byte.
    var vexExtended: UInt8? = nil
    /// The VEX/EVEX opcode map: 1 is the plain 0x0f map, 2 the three-byte
    /// 0x0f 38 map and 3 the immediate-form 0x0f 3a map. A two-byte VEX
    /// prefix implies map 1.
    var vexMap: UInt8 = 0
    var evex = false
    /// EVEX.L'L: 0 is 128 bits, 1 is 256 and 2 is 512. Value 3 is reserved
    /// for every whole-image move represented here.
    var evexLL: UInt8 = 0
    /// True when the inverted EVEX.R or EVEX.R' prefix bit names an active
    /// high register-number bit. EVEX.R supplies bit three of the vector
    /// index and EVEX.R' bit four.
    var evexRext = false
    var evexRPrimeExt = false
    var opcode: UInt8 = 0
    var haveOpcode = false

    while !haveOpcode {
      guard let byte = nextByte() else { return nil }
      switch byte {
      case 0xf0:
        // LOCK is not defined for the MOV forms represented here. A hardware
        // memory exit cannot be caused by an instruction the CPU would
        // instead have rejected, so fail closed on contradictory bytes.
        return nil
      case 0x66:
        rexW = false
        rexR = false
        operandOverride = true
        mandatory = 0x66
        rexPresent = false
      case 0x67:
        rexW = false
        rexR = false
        addressOverride = true
        rexPresent = false
      case 0xf2, 0xf3:
        // Repeated scalar MOV is still one memory access. For the vector
        // opcodes these are mandatory prefix classes instead.
        rexW = false
        rexR = false
        mandatory = byte
        repeatBytePresent = true
        rexPresent = false
      case 0x26, 0x2e, 0x36, 0x3e, 0x64, 0x65:
        // Segment override selection affects translation, which the caller's
        // fault address already records, not width or register ownership.
        rexW = false
        rexR = false
        rexPresent = false
      case 0x40...0x4f where longMode:
        rexPresent = true
        rexW = byte & 8 != 0
        rexR = byte & 4 != 0
      case 0xc5 where longMode && !vex && !evex:
        // Two-byte VEX: implied 0x0f map, then the opcode byte itself.
        guard let payload = nextByte() else { return nil }
        // Record vvvv rather than rejecting it here: the VEX memory forms
        // of MOVLPS/MOVHPS and MOVLPD/MOVHPD use it as their merge-source
        // register, while every other represented move reserves it as ones.
        vvvvField = (payload >> 3) & 0xf
        vex = true
        vexMap = 1
        rexPresent = false
        rexW = false
        vexRext = payload & 0x80 == 0
        vexL = payload & 4 != 0
        vexPP = payload & 3
        guard let next = nextByte() else { return nil }
        vexExtended = next
        opcode = 0x0f
        haveOpcode = true
      case 0xc4 where longMode && !vex && !evex:
        // Three-byte VEX. The plain vector moves are in the 0x0f map,
        // broadcasts and MOVNTDQA are contiguous moves in the 0x0f 38 map,
        // and the lane insertions/extractions are in the 0x0f 3a map.
        guard let first = nextByte(), let second = nextByte() else { return nil }
        guard first & 0x1c == 0, first & 3 >= 1 && first & 3 <= 3
        else { return nil }
        vvvvField = (second >> 3) & 0xf
        vex = true
        vexMap = first & 3
        rexPresent = false
        vexRext = first & 0x80 == 0
        vexW = second & 0x80 != 0
        vexL = second & 4 != 0
        vexPP = second & 3
        guard let next = nextByte() else { return nil }
        vexExtended = next
        opcode = 0x0f
        haveOpcode = true
      case 0x62 where longMode && !vex && !evex:
        // EVEX in the 0x0f map. Plain whole-image moves reserve the vvvv
        // field, have no broadcast bit and use no opmask. Masked forms are
        // deliberately not collapsed into one contiguous memory exit: their
        // inactive elements are not accessed by hardware, while service as
        // one range would read or write exactly those device bytes.
        guard let p0 = nextByte(), let p1 = nextByte(), let p2 = nextByte() else { return nil }
        // EVEX carries a three-bit opcode map in P0's low bits; bit three
        // remains reserved zero. Maps one and two hold the AVX/AVX-512 moves
        // below, map three the unmasked lane insertions/extractions and map
        // five the scalar FP16 move. Other maps either have no contiguous
        // move this contract represents or are reserved.
        let map = p0 & 7
        guard p0 & 0x08 == 0, map == 1 || map == 2 || map == 3 || map == 5,
          p1 & 4 != 0, p2 & 0x97 == 0
        else { return nil }
        vvvvField = (p1 >> 3) & 0xf
        evexVPrimeOne = p2 & 8 != 0
        evex = true
        vexMap = map
        vex = false
        rexPresent = false
        vexW = p1 & 0x80 != 0
        evexLL = (p2 >> 5) & 3
        guard evexLL != 3 else { return nil }
        vexPP = p1 & 3
        evexRext = p0 & 0x80 == 0
        evexRPrimeExt = p0 & 0x10 == 0
        guard let next = nextByte() else { return nil }
        vexExtended = next
        opcode = 0x0f
        haveOpcode = true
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
    var byteReverse = false
    var byteLane: UInt64 = 0
    var immediate: UInt64? = nil
    var target: UInt64? = nil
    var usesModRM = true
    var consumesMoffs = false
    var usesRegister = true
    var requiresZeroOpcodeDigit = false
    var byteRegisterOperand = false
    var vector = false
    var vectorShape: UInt8 = 0
    var vectorMergeRegister = x64MMIONoTargetRegister
    /// True for the VEX and unmasked EVEX map-three lane insertion and
    /// extraction encodings, whose trailing immediate byte is architectural
    /// lane evidence rather than a scalar store datum.
    var vectorLaneImmediate = false
    /// The architectural lane-index bits of that immediate. All higher bits
    /// are ignored by these insertion/extraction forms.
    var vectorLaneImmediateMask: UInt8 = 1

    // The prefix class of a vector opcode: for a VEX encoding its pp field,
    // for a legacy encoding the most recent prefix byte, zero when there is none.
    let prefixed = vex || evex
    let class66 = prefixed ? vexPP == 1 : mandatory == 0x66
    let classF3 = prefixed ? vexPP == 2 : mandatory == 0xf3
    let classF2 = prefixed ? vexPP == 3 : mandatory == 0xf2
    let classNone = !class66 && !classF3 && !classF2

    /// Classify one vector move into width, direction and lane shape. Half
    /// moves are exactly eight bytes in one lane of the register image; the
    /// whole-image moves are `bytes` wide with every other written lane zero.
    func vectorMove(_ bytes: UInt64, shape: UInt8) {
      vector = true
      vectorShape = shape
      accessWidth = bytes
      outputWidth = bytes
    }

    /// Whether EVEX.W carries the packed single/double precision evidence
    /// of opcodes whose unprefixed class is single precision and whose 0x66
    /// class is double precision. VEX spellings are WIG for these opcodes;
    /// only the EVEX spelling makes the bit architectural opcode evidence.
    func packedWidthEvidenceValid() -> Bool {
      !evex || (classNone && !vexW) || (class66 && vexW)
    }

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
      guard writeFault, !vex else { return nil }
      accessWidth = opcode == 0x88 ? 1 : operandWidth
      outputWidth = accessWidth
      byteRegisterOperand = accessWidth == 1
    case 0x8a, 0x8b:
      guard readFault, !vex else { return nil }
      accessWidth = opcode == 0x8a ? 1 : operandWidth
      outputWidth = accessWidth
      byteRegisterOperand = accessWidth == 1
    case 0xc6, 0xc7:
      guard writeFault, !vex else { return nil }
      accessWidth = opcode == 0xc6 ? 1 : operandWidth
      outputWidth = accessWidth
      usesRegister = false
      requiresZeroOpcodeDigit = true
    case 0xa0, 0xa1:
      guard readFault, !vex else { return nil }
      usesModRM = false
      consumesMoffs = true
      accessWidth = opcode == 0xa0 ? 1 : operandWidth
      outputWidth = accessWidth
      target = 0
    case 0xa2, 0xa3:
      guard writeFault, !vex else { return nil }
      usesModRM = false
      consumesMoffs = true
      accessWidth = opcode == 0xa2 ? 1 : operandWidth
      outputWidth = accessWidth
      target = 0
    case 0xd7:
      // XLAT/XLATB: AL is replaced by the byte at the table address. The
      // faulting address is hardware's already translated evidence, so the
      // instruction has no ModRM byte or inline address bytes to consume.
      // Its register effect is exactly a byte load into lane zero of RAX.
      guard readFault, !vex else { return nil }
      usesModRM = false
      accessWidth = 1
      outputWidth = 1
      target = 0
    case 0x63:
      // MOVSDX exists only in 64-bit mode. In legacy opcode maps 0x63 is ARPL,
      // a read-modify-write form this single-exit representation must not invent.
      guard readFault, longMode, !vex else { return nil }
      accessWidth = operandWidth == 2 ? 2 : 4
      outputWidth = operandWidth
      signExtend = true
    case 0x0f:
      let extended: UInt8
      if let vexExtended {
        extended = vexExtended
      } else {
        guard let byte = nextByte() else { return nil }
        extended = byte
      }
      // vvvv is architectural source-register evidence only for the
      // VEX/EVEX MOVLPS/MOVHPS and MOVLPD/MOVHPD memory loads and the
      // lane-insertion loads. Every other represented memory move has no
      // vector source operand and therefore
      // requires both the four ones in vvvv and EVEX.v' set. In particular
      // a non-one field never makes an arithmetic vector instruction into
      // a plain move, and v' must not silently select a high source lane in
      // a reserved form.
      let mergingHalfLoad = prefixed && vexMap == 1
        && (extended == 0x12 || extended == 0x16) && (classNone || class66)
      let mergingInsertLoad = vexMap == 3
        && (extended == 0x18 || extended == 0x38 || extended == 0x1a || extended == 0x3a)
        && class66
      if prefixed && !mergingHalfLoad && !mergingInsertLoad {
        guard vvvvField == 0xf, !evex || evexVPrimeOne else { return nil }
      }
      if prefixed, vexMap != 1 {
        let wideningMove = extended >= 0x20 && extended <= 0x25
          || extended >= 0x30 && extended <= 0x35
        let narrowingMove = extended >= 0x10 && extended <= 0x15
          || wideningMove
        let map2Move = vexMap == 2
          && (extended == 0x2a || extended == 0x18 || extended == 0x19 || extended == 0x1a
            || extended == 0x1b || extended == 0x58 || extended == 0x59 || extended == 0x5a
            || extended == 0x5b || extended == 0x78 || extended == 0x79 || narrowingMove)
        let map5Scalar = evex && vexMap == 5
          && (extended == 0x10 || extended == 0x11 || extended == 0x6e || extended == 0x7e)
        let map3LaneMove = vexMap == 3
          && (extended == 0x18 || extended == 0x19 || extended == 0x38 || extended == 0x39
            || extended == 0x1a || extended == 0x1b || extended == 0x3a || extended == 0x3b)
        guard map2Move || map5Scalar || map3LaneMove else { return nil }
      }

      /// Apply one PMOVSX/PMOVZX opcode after its exact map has been
      /// resolved. Legacy encodings reach this through the third byte of
      /// 0x0f 38; VEX and EVEX encodings reach it through their prefix-
      /// selected map-two opcode byte.
      func wideningVectorMove(_ moveOpcode: UInt8) -> Bool {
        guard readFault, class66 else { return false }
        let imageWidth: UInt64 = evex ? UInt64(16) << UInt64(evexLL) : (vex && vexL ? 32 : 16)
        let ratio: UInt64
        switch moveOpcode & 0xf {
        case 0: ratio = 2  // byte to word
        case 1: ratio = 4  // byte to doubleword
        case 2: ratio = 8  // byte to quadword
        case 3: ratio = 2  // word to doubleword
        case 4: ratio = 4  // word to quadword
        default: ratio = 2  // doubleword to quadword
        }
        vectorMove(imageWidth / ratio, shape: (moveOpcode < 0x30 ? 11 : 17) + (moveOpcode & 0xf))
        outputWidth = imageWidth
        return true
      }

      /// Apply one unmasked EVEX VPMOV narrowing-store opcode. Opcode rows
      /// 0x30, 0x20 and 0x10 are truncation, signed saturation and unsigned
      /// saturation respectively; their low nibble names the same six width
      /// pairs as the extending loads, in the inverse direction. These forms
      /// exist only in the F3 class of map two and are architecturally W0.
      func narrowingVectorMove(_ moveOpcode: UInt8) -> Bool {
        guard writeFault, evex, classF3, !vexW else { return false }
        let imageWidth = UInt64(16) << UInt64(evexLL)
        let ratio: UInt64
        switch moveOpcode & 0xf {
        case 0: ratio = 2  // word to byte
        case 1: ratio = 4  // doubleword to byte
        case 2: ratio = 8  // quadword to byte
        case 3: ratio = 2  // doubleword to word
        case 4: ratio = 4  // quadword to word
        default: ratio = 2  // quadword to doubleword
        }
        let shapeBase: UInt8 = moveOpcode >= 0x30 ? 23 : (moveOpcode >= 0x20 ? 29 : 35)
        vectorMove(imageWidth / ratio, shape: shapeBase + (moveOpcode & 0xf))
        outputWidth = imageWidth
        return true
      }

      /// Apply one map-three lane insertion or extraction. The lane
      /// immediate itself is consumed only after ModRM addressing bytes,
      /// but direction, prefix class, vector length and W evidence are all
      /// opcode facts known here.
      func laneMove(_ moveOpcode: UInt8) -> Bool {
        let extraction = moveOpcode == 0x19 || moveOpcode == 0x39
          || moveOpcode == 0x1b || moveOpcode == 0x3b
        let wide = moveOpcode == 0x1a || moveOpcode == 0x1b
          || moveOpcode == 0x3a || moveOpcode == 0x3b
        // VEX requires its W0 spelling and 256-bit length for the 128-bit
        // forms. EVEX accepts either W spelling because the single/double
        // element forms move the same bits. It defines no 128-bit destination
        // lane-insertion form: LL one is a YMM lane pair and LL two any of a
        // ZMM's four. The 256-bit forms are EVEX.512-only and use one lane
        // bit to select a ZMM half. Masked EVEX forms remain sparse and never
        // reach this decoder through the EVEX prefix admission above.
        let laneLength = wide ? evexLL == 2 : (vex ? vexL : evexLL != 0)
        guard extraction ? writeFault : readFault, vex != evex, class66, laneLength,
          evex || !vexW, !wide || evex
        else { return false }
        vectorMove(wide ? 32 : 16, shape: extraction ? (wide ? 51 : 45) : (wide ? 49 : 41))
        outputWidth = evex ? UInt64(16) << UInt64(evexLL) : 32
        vectorLaneImmediate = true
        vectorLaneImmediateMask = wide || !evex || evexLL != 2 ? 1 : 3
        if !extraction {
          vectorMergeRegister = x64MMIOVectorRegisterBase + UInt64(15 - vvvvField)
            + (evex && !evexVPrimeOne ? 16 : 0)
        }
        return true
      }

      switch extended {
      case 0x38:
        if vexMap == 3 {
          // VINSERTI128 is opcode 0x38 of the prefix-selected map-three
          // encoding, not the escape byte of legacy three-byte map 0x38.
          guard laneMove(extended) else { return nil }
        } else {
          // Three-byte map 0x38. MOVBE is its plain scalar memory move: F0
          // loads memory into the register byte-reversed and F1 stores the
          // register byte-reversed. The 0x66 prefix remains the operand-size
          // override for MOVBE, while F2 names CRC32 instead, so a mandatory
          // repeat class is never collapsed into a byte-reversed move. There
          // are no VEX or EVEX MOVBE encodings in this decoder's maps.
          guard let third = nextByte(), !vex, !evex else { return nil }
          switch third {
        case 0x20, 0x21, 0x22, 0x23, 0x24, 0x25,
          0x30, 0x31, 0x32, 0x33, 0x34, 0x35:
          guard wideningVectorMove(third) else { return nil }
        case 0x2a:
          // MOVNTDQA xmm, m128. Its non-temporal cache evidence does not
          // change the contiguous load effect; the bytes merge into the same
          // whole vector image as any plain integer vector load. The opcode
          // is defined only in the mandatory 0x66 class and there is no byte
          // or scalar-width form.
          guard readFault, class66, !repeatBytePresent else { return nil }
          vectorMove(16, shape: 1)
        case 0xf0:
          guard readFault, !repeatBytePresent else { return nil }
          accessWidth = operandWidth
          outputWidth = operandWidth
          byteReverse = true
        case 0xf1:
          guard writeFault, !repeatBytePresent else { return nil }
          accessWidth = operandWidth
          outputWidth = operandWidth
          byteReverse = true
        case 0xf9:
          // MOVDIRI memory, register: one direct store of exactly the
          // architectural operand width. Its write-combining device semantics
          // are why the instruction exists, but the effect seen by the device
          // is still this single contiguous register-width write. In 64-bit
          // mode REX.W selects eight bytes; otherwise the form is four bytes.
          // Operand-size 0x66 is architecturally invalid for this fixed-width
          // instruction, while repeat-class bytes carry no operation evidence.
          guard writeFault, !vex, !evex, !operandOverride else { return nil }
          accessWidth = rexW ? 8 : 4
          outputWidth = accessWidth
        default:
          return nil
          }
        }
      case 0xb6, 0xbe, 0xb7, 0xbf:
        guard readFault, !vex, !evex else { return nil }
        accessWidth = extended == 0xb6 || extended == 0xbe ? 1 : 2
        outputWidth = operandWidth
        signExtend = extended == 0xbe || extended == 0xbf
      case 0x2a:
        // VEX/EVEX MOVNTDQA in the 0x0f 38 map. Like the other whole-image
        // vector moves, VEX.L or EVEX.L'L is the image width; the legacy
        // encoding is decoded through escape byte 0x38 above instead. VEX
        // spells the form WIG, while EVEX narrows it architecturally to W0.
        guard readFault, prefixed, vexMap == 2, class66, !evex || !vexW else { return nil }
        vectorMove(evex ? UInt64(16) << UInt64(evexLL) : (vexL ? 32 : 16), shape: 1)
      case 0x2b:
        // MOVNTPS/MOVNTPD memory, xmm/ymm/zmm: whole-vector non-temporal
        // stores. Write-combining memory ordering is irrelevant to the one
        // device write; the exact bytes remain the vector-state lanes.
        guard writeFault, vexMap == 1 || !prefixed, classNone || class66,
          packedWidthEvidenceValid()
        else { return nil }
        vectorMove(evex ? UInt64(16) << UInt64(evexLL) : (vex && vexL ? 32 : 16), shape: 1)
      case 0xc3:
        // MOVNTI memory, register: the non-temporal scalar integer store.
        // Its write-combining memory-ordering evidence does not change what
        // a single store does to a device, so it is exactly the plain write
        // of its operand width. There is no byte form and no VEX or EVEX
        // encoding in this decoder's maps; repeat-class bytes are inert
        // length bytes rather than opcode evidence.
        guard writeFault, !vex, !evex else { return nil }
        accessWidth = operandWidth
        outputWidth = operandWidth
      case 0x10, 0x11:
        if vexMap == 2 {
          // In map two these opcode numbers are the unsigned-saturating
          // VPMOVUSWB/VPMOVUSDB narrowing stores, not MOVUPS/UPD.
          guard narrowingVectorMove(extended) else { return nil }
        } else {
          // MOVUPS/UPD whole-image moves, or the scalar MOVSS/MOVSD memory
          // forms, which zero the rest of the lanes they write exactly like a
          // short whole-image move. Scalar widths are fixed; VEX.L selects the
          // image width of the 16/32-byte forms and is reserved for a scalar.
          guard extended == 0x10 ? readFault : writeFault else { return nil }
          if class66 || classNone {
            if evex {
              guard vexMap == 1, packedWidthEvidenceValid() else { return nil }
              vectorMove(UInt64(16) << UInt64(evexLL), shape: 1)
            } else {
              guard !vexL || vex else { return nil }
              vectorMove(vex && vexL ? 32 : 16, shape: 1)
            }
          } else {
            // Scalar MOVSS/MOVSD memory forms. EVEX encodes the same one
            // contiguous memory effect with vvvv reserved (already enforced)
            // and zeroes the destination past the scalar lane through the
            // maximum vector length. Unlike its register/register form, the
            // memory form has no merge source. EVEX.W is opcode evidence here:
            // W0 is MOVSS and W1 MOVSD, both in map one and only at LL zero.
            // EVEX map five's F3/W0 form is the AVX512-FP16 VMOVSH memory
            // form, the same scalar shape at two bytes.
            if evex {
              guard evexLL == 0 else { return nil }
              if classF3 {
                if vexMap == 5 {
                  guard !vexW else { return nil }
                  vectorMove(2, shape: 1)
                } else {
                  guard vexMap == 1, !vexW else { return nil }
                  vectorMove(4, shape: 1)
                }
              } else {
                guard classF2, vexMap == 1, vexW else { return nil }
                vectorMove(8, shape: 1)
              }
            } else {
              guard !vexL else { return nil }
              vectorMove(classF3 ? 4 : 8, shape: 1)
            }
          }
        }
      case 0x28, 0x29:
        // MOVAPS/MOVAPD whole-image moves. Their alignment requirement is
        // evidence the faulting CPU already enforced before the data access;
        // once such an exit exists, the contiguous memory effect itself is
        // exactly the same shape as its unaligned-moving counterpart.
        guard extended == 0x28 ? readFault : writeFault, classNone || class66,
          !evex || vexMap == 1, packedWidthEvidenceValid()
        else { return nil }
        vectorMove(evex ? UInt64(16) << UInt64(evexLL) : (vex && vexL ? 32 : 16), shape: 1)
      case 0xf0:
        // LDDQU xmm/ymm, memory: a contiguous integer-vector load. It exists
        // in the F2 class with legacy and VEX encodings only; despite the
        // opcode number there is no connection with the scalar three-byte
        // 0x0f 38 map's MOVBE opcode.
        guard readFault, classF2, !evex else { return nil }
        vectorMove(vex && vexL ? 32 : 16, shape: 1)
      case 0x6f, 0x7f:
        // MOVDQA/MOVDQU. The unprefixed opcode is the MMX form, outside the
        // vector-register state this representation covers.
        guard extended == 0x6f ? readFault : writeFault,
          class66 || classF3 || (evex && classF2), !evex || vexMap == 1
        else { return nil }
        if evex {
          vectorMove(UInt64(16) << UInt64(evexLL), shape: 1)
        } else {
          vectorMove(vex && vexL ? 32 : 16, shape: 1)
        }
      case 0x6e:
        // MOVD/MOVQ xmm, m32/m64: a load only with the 0x66 class. EVEX
        // map one uses the same W0/W1 width evidence at the fixed XMM
        // length. EVEX map five's class is instead VMOVW xmm, m16, whose
        // scalar input is one word; its W bit is architecturally ignored.
        guard readFault, class66, !evex || evexLL == 0 else { return nil }
        if evex && vexMap == 5 {
          vectorMove(2, shape: 1)
        } else {
          vectorMove((prefixed ? vexW : rexW) ? 8 : 4, shape: 1)
        }
      case 0x7e:
        // With the 0x66 class this is the MOVD/MOVQ store m32/m64, xmm; with
        // 0xf3 it is the MOVQ xmm, m64 load. The two directions share one
        // opcode byte, so the qualification decides which is coherent.
        if class66 {
          guard writeFault, !evex || evexLL == 0 else { return nil }
          if evex && vexMap == 5 {
            vectorMove(2, shape: 1)
          } else {
            vectorMove((prefixed ? vexW : rexW) ? 8 : 4, shape: 1)
          }
        } else {
          // The F3 form is the dedicated MOVQ xmm, m64 load. Its EVEX
          // spelling is fixed width W1; legacy and VEX spellings carry no
          // architectural W evidence here.
          guard readFault, classF3, !evex || evexLL == 0 && vexW else { return nil }
          vectorMove(8, shape: 1)
        }
      case 0xd6:
        // MOVQ m64, xmm, the dedicated quadword store. EVEX encodes it as
        // W1 at the fixed XMM length.
        guard writeFault, class66, !evex || evexLL == 0 && vexW else { return nil }
        vectorMove(8, shape: 1)
      case 0xe7:
        // MOVNTDQ memory, xmm/ymm/zmm, the integer-vector non-temporal
        // whole-image store. It exists only in the mandatory 0x66 class.
        guard writeFault, vexMap == 1 || !prefixed, class66 else { return nil }
        vectorMove(evex ? UInt64(16) << UInt64(evexLL) : (vex && vexL ? 32 : 16), shape: 1)
      case 0x14, 0x15, 0x20, 0x21, 0x22, 0x23, 0x24, 0x25,
        0x30, 0x31, 0x32, 0x33, 0x34, 0x35:
        // The packed extending loads and narrowing stores share this opcode
        // rectangle in the 0x0f 38 map, separated by direction and mandatory
        // class: a read in the 0x66 class is PMOVSX/PMOVZX, while an EVEX
        // write in the F3 class is VPMOV. Opcode order is byte/word/
        // doubleword against word/doubleword/quadword element widths;
        // opcodes 0x20 through 0x25 are signed extension or signed
        // saturation, 0x30 through 0x35 zero extension or truncation, and
        // 0x14/0x15 complete the unsigned-saturating store row begun at the
        // conflicting MOVUPS/half-move opcode numbers above.
        if writeFault {
          guard narrowingVectorMove(extended) else { return nil }
        } else {
          guard extended >= 0x20, prefixed, vexMap == 2, wideningVectorMove(extended)
          else { return nil }
        }
      case 0x39, 0x3a, 0x3b:
        // The integer extraction opcode and the two 256-bit integer lane
        // opcodes belong to the map-three lane-move rectangle whose integer
        // 128-bit insertion opcode is handled at 0x38 above.
        guard vexMap == 3, laneMove(extended) else { return nil }
      case 0x78, 0x79, 0x58, 0x59, 0x5a, 0x5b, 0x18, 0x19, 0x1a, 0x1b:
        if vexMap == 3 {
          // The floating-point lane opcodes share these numeric bytes with
          // broadcast rows of map two. In map three they instead move one
          // exact contiguous 128- or 256-bit lane group. The immediate's low
          // lane-index bits are architectural evidence; these forms ignore
          // its upper bits rather than giving them a second lane meaning.
          guard extended == 0x18 || extended == 0x19 || extended == 0x1a
            || extended == 0x1b, laneMove(extended)
          else { return nil }
        } else {
          // Broadcast loads in the 0x0f 38 map. Their architectural input is
          // one small contiguous element or tile and every destination lane is
          // a repetition of those exact bytes, so a lane-tile broadcast is one
          // serviceable device read even though the register image widens it.
          // VEX forms are W0 where the architecture encodes a W bit at all;
          // EVEX uses W1 only for the qword forms. At opcode 0x59 its W0
          // form is VBROADCASTI32X2 and at 0x19 VBROADCASTF32X2; those W
          // alternatives differ in element interpretation but are the same
          // eight-byte lane replication, as are the two interpretations of
          // 0x1a/0x5a and 0x1b/0x5b.
          guard readFault, prefixed, vexMap == 2, class66 else { return nil }
          let imageWidth: UInt64 = evex ? UInt64(16) << UInt64(evexLL) : (vexL ? 32 : 16)
          switch extended {
          case 0x78, 0x79:
            guard !vexW else { return nil }
            vectorMove(extended == 0x78 ? 1 : 2, shape: extended == 0x78 ? 7 : 8)
          case 0x58, 0x18:
            guard !vexW else { return nil }
            vectorMove(4, shape: 9)
          case 0x59:
            guard evex || !vexW else { return nil }
            vectorMove(8, shape: 10)
          case 0x19:
            guard imageWidth >= 32, evex || !vexW else { return nil }
            vectorMove(8, shape: 10)
          case 0x1a, 0x5a:
            guard imageWidth >= 32, evex || !vexW else { return nil }
            vectorMove(16, shape: 10)
          default:
            guard evex, imageWidth == 64 else { return nil }
            vectorMove(32, shape: 10)
          }
          outputWidth = imageWidth
        }
      case 0x12, 0x16:
        if extended == 0x12, vexMap == 2 {
          // In map two opcode 0x12 is the unsigned-saturating VPMOVUSQB
          // narrowing store, never a half or duplicating load.
          guard narrowingVectorMove(extended) else { return nil }
        } else {
          // MOVLPS/MOVLPD and MOVHPS/MOVHPD loads put eight bytes into the
          // low or high lane. A legacy encoding preserves the rest of its
          // XMM target. A VEX/EVEX memory encoding is instead the exact
          // three-register merge form `dest = merge-source lane, memory lane`
          // written as only two register operands in assembly: vvvv names
          // the merge-source register, the unaffected XMM lane comes from it
          // and every lane above the XMM pair is zero. The F3 forms load a
          // contiguous single-precision vector and duplicate each even or
          // odd element into both halves of its lane; F2 at 0x12 is MOVDDUP,
          // whose input width is half the destination image because every
          // source double lane is duplicated. Those duplicating forms have
          // vvvv reserved exactly like the whole-image moves.
          guard readFault else { return nil }
          if classF3 {
            guard !evex || (vexMap == 1 && !vexW) else { return nil }
            vectorMove(
              evex ? UInt64(16) << UInt64(evexLL) : (vex && vexL ? 32 : 16),
              shape: extended == 0x12 ? 4 : 5)
          } else if classF2 {
            guard extended == 0x12, !evex || (vexMap == 1 && vexW) else { return nil }
            vectorMove(
              evex ? UInt64(8) << UInt64(evexLL) : (vex && vexL ? 16 : 8),
              shape: 6)
          } else {
            guard classNone || class66, !prefixed || vexMap == 1,
              !vexL, !evex || evexLL == 0, packedWidthEvidenceValid()
            else { return nil }
            vectorMove(8, shape: extended == 0x12 ? 2 : 3)
            if prefixed {
              vectorMergeRegister = x64MMIOVectorRegisterBase
                + UInt64(15 - vvvvField) + (evexVPrimeOne ? 0 : 16)
            }
          }
        }
      case 0x13, 0x17:
        if extended == 0x13, vexMap == 2 {
          // In map two opcode 0x13 is the unsigned-saturating VPMOVUSDW
          // narrowing store, never a half store.
          guard narrowingVectorMove(extended) else { return nil }
        } else {
          // The half stores are a plain eight-byte memory effect; VEX and
          // EVEX both encode them without a merge. They exist only at the
          // 128-bit vector length, so VEX.L and EVEX.L'L are reserved here.
          guard writeFault, classNone || class66, !vexL, !evex || vexMap == 1,
            !evex || evexLL == 0, packedWidthEvidenceValid()
          else { return nil }
          vectorMove(8, shape: extended == 0x13 ? 2 : 3)
        }
      default:
        return nil
      }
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
        if vector {
          // The vector register number extends with REX.R in a legacy
          // encoding, with inverted VEX.R in a VEX one, and with EVEX.R
          // plus EVEX.R' in an EVEX one, reaching all thirty-two vector
          // registers.
          let high = evex ? evexRext : (vex ? vexRext : (rexPresent && rexR))
          target = x64MMIOVectorRegisterBase + digit + (high ? 8 : 0)
            + (evex && evexRPrimeExt ? 16 : 0)
        } else {
          let decoded = operandRegister(digit, byteWidth: byteRegisterOperand)
          target = decoded.0
          byteLane = decoded.1
        }
      }
      guard consumeModRMDisplacement(modrm) else { return nil }
    } else {
      guard skipBytes(consumesMoffs ? Int(addressWidth / 8) : 0) else { return nil }
    }

    if vectorLaneImmediate {
      guard let lane = nextByte() else { return nil }
      vectorShape += lane & vectorLaneImmediateMask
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
    guard width == 1 || width == 2 || width == 4 || width == 8 || width == 16 || width == 32
      || width == 64,
      guestPhysicalAddress <= UInt64.max - (width - 1),
      registered(guestPhysicalAddress, width)
    else { return nil }

    address = guestPhysicalAddress
    write = writeFault
    register = target ?? x64MMIONoTargetRegister
    self.instructionLength = instructionLength
    self.vector = vector
    self.vectorMergeRegister = vectorMergeRegister
    self.outputWidth = outputWidth
    self.signExtend = signExtend
    self.byteReverse = byteReverse
    self.byteLane = byteLane
    self.immediate = immediate
    self.vectorShape = vectorShape
    vexEncoding = vex || evex
    // A vector target is no GPR index; nothing scalar is ever read for it.
    originalRegister = vector ? 0 : (target.map(readGPR) ?? 0)
  }

  private static func mask(_ width: UInt64) -> UInt64 {
    width == 8 ? UInt64.max : (UInt64(1) << (width * 8)) - 1
  }

  private static func byteReversed(_ value: UInt64, width: UInt64) -> UInt64 {
    var result: UInt64 = 0
    for byte in 0..<width {
      result |= ((value >> (byte * 8)) & 0xff) << ((width - byte - 1) * 8)
    }
    return result
  }

  private func registerValue(_ value: UInt64) -> UInt64 {
    let selected = width == 1 && byteLane != 0 ? (value >> 8) & 0xff : value & Self.mask(width)
    return byteReverse ? Self.byteReversed(selected, width: width) : selected
  }

  public func exit(readGPR: (UInt64) -> UInt64) -> ExitRecord {
    var data: UInt64 = 0
    if write && !vector {
      if let immediate {
        data = immediate & Self.mask(width)
      } else if register != x64MMIONoTargetRegister {
        data = registerValue(readGPR(register))
      }
    }
    // A vector store's data word is zero by contract: the source image is
    // the target register's lanes of the vCPU's vector-state register set,
    // which the VMM reads through register set 6 rather than a scalar word
    // that could never hold it. Lane-preserving stores publish those bytes
    // directly; narrowing stores publish the exact packed transformation
    // `vectorStoreMemoryLanes` defines from the same source lanes.
    return ExitRecord(
      reason: .mmio, address: address, width: width, write: write, data: data,
      registerIndex: register, vector: vector)
  }

  /// Complete a successfully serviced read against the same stopped vCPU. Byte
  /// and word writes preserve the unaffected architectural bits; a 32-bit
  /// register write zero-extends, and MOVZX/MOVSX/MOVSXD extend only the
  /// access-width value after the device supplied it. Vector loads are never
  /// completed here: their lanes reach the vector-state image directly.
  public func completeLoad(_ value: UInt64, writeGPR: (UInt64, UInt64) -> Void) {
    guard !write, !vector, register != x64MMIONoTargetRegister else { return }
    let accessMask = Self.mask(width)
    var data = value & accessMask
    if byteReverse { data = Self.byteReversed(data, width: width) }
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

  /// The exact lane writes a serviced vector load makes into the target
  /// register's image. `lane` supplies the device data as little-endian
  /// 8-byte lanes zero-padded past the access width; `mergeLane` supplies
  /// lanes of `vectorMergeRegister` when the decoded VEX/EVEX half-load has
  /// one, and `writeLane` receives every lane the instruction writes, in
  /// order, and nothing else — the lanes it does not name keep the register's
  /// previous bytes.
  ///
  /// A whole-image legacy SSE load writes the two XMM lanes: the access
  /// bytes zero-padded to a lane boundary, then zero — the scalar MOVSS,
  /// MOVSD, MOVD and MOVQ memory forms zero the rest of the XMM register,
  /// never merge it. A VEX-encoded load writes all eight lanes to the
  /// implementation's vector length, zero past the access bytes; on a machine
  /// without wider vector state the upper lanes simply have no image to
  /// occupy. A legacy low/high half load writes only its one lane. The
  /// VEX/EVEX form instead writes its memory lane, copies the other XMM lane
  /// from the decoded merge source and zeroes every lane above lane one.
  public func completeVectorLoad(
    mergeLane readMergeLane: (UInt64) -> UInt64 = { _ in 0 },
    lane readLane: (UInt64) -> UInt64, writeLane: (UInt64, UInt64) -> Void
  ) {
    guard vector, !write, vectorShape != 0 else { return }
    if vectorShape == 49 || vectorShape == 50 {
      // EVEX 256-bit lane insertion. The four contiguous input lanes replace
      // the selected ZMM half; the other half is exactly the merge source.
      let insertionBase = UInt64(vectorShape - 49) * 4
      for laneIndex in 0..<UInt64(8) {
        if laneIndex >= insertionBase && laneIndex < insertionBase + 4 {
          writeLane(laneIndex, readLane(laneIndex - insertionBase))
        } else {
          writeLane(laneIndex, readMergeLane(laneIndex))
        }
      }
      return
    }
    if vectorShape >= 41 && vectorShape <= 44 {
      // VINSERTF/I lane insertion. The two contiguous input lanes replace
      // the selected lane pair of the first source; the other lanes of the
      // architectural destination width are the merge register's, and every
      // lane above that width is the VEX/EVEX architectural zero write.
      let insertionBase = UInt64(vectorShape - 41) * 2
      let active = outputWidth / 8
      for laneIndex in 0..<UInt64(8) {
        let value: UInt64
        if laneIndex >= insertionBase && laneIndex < insertionBase + 2 {
          value = readLane(laneIndex - insertionBase)
        } else if laneIndex < active {
          value = readMergeLane(laneIndex)
        } else {
          value = 0
        }
        writeLane(laneIndex, value)
      }
      return
    }
    if vectorShape == 2 || vectorShape == 3 {
      let memoryLane = UInt64(vectorShape - 2)
      guard vectorMergeRegister != x64MMIONoTargetRegister else {
        writeLane(memoryLane, readLane(0))
        return
      }
      // Both VEX and EVEX spellings of these memory half-loads are fixed at
      // the XMM length. Their merge result still observes the architectural
      // zeroing rule of a prefixed vector write through the implementation's
      // maximum vector lane count.
      for laneIndex in 0..<UInt64(8) {
        let value: UInt64
        if laneIndex == memoryLane {
          value = readLane(0)
        } else if laneIndex < 2 {
          value = readMergeLane(laneIndex)
        } else {
          value = 0
        }
        writeLane(laneIndex, value)
      }
      return
    }
    if vectorShape == 4 || vectorShape == 5 {
      // MOVSLDUP/MOVSHDUP. Each 64-bit lane of the contiguous input holds
      // two single-precision lanes; the selected even or odd one is copied
      // into both halves of the corresponding destination lane. The input
      // width is the full destination vector width, unlike MOVDDUP's half.
      let covered = width / 8
      let total: UInt64 = vexEncoding ? 8 : 2
      for laneIndex in 0..<total {
        var value: UInt64 = 0
        if laneIndex < covered {
          let source = readLane(laneIndex)
          let element = vectorShape == 4 ? source & 0xffff_ffff : source >> 32
          value = element | element << 32
        }
        writeLane(laneIndex, value)
      }
      return
    }
    if vectorShape == 6 {
      // MOVDDUP. Source lane zero feeds destination lanes zero and one,
      // source lane one feeds lanes two and three and so on; therefore the
      // architectural memory access is half as wide as the vector image it
      // writes. Upper lanes of a narrower VEX/EVEX destination still zero.
      let writtenLanes = width / 4
      let total: UInt64 = vexEncoding ? 8 : 2
      for laneIndex in 0..<total {
        writeLane(laneIndex, laneIndex < writtenLanes ? readLane(laneIndex / 2) : 0)
      }
      return
    }
    if vectorShape == 7 || vectorShape == 8 || vectorShape == 9 {
      // Sub-lane scalar broadcasts. The device read is zero-padded in lane
      // zero, then its one byte, word or doubleword is repeated through the
      // whole 64-bit lane. Every lane of the destination vector width writes
      // that repeated lane; VEX/EVEX lanes above it are architecturally zero.
      let elementBits: UInt64 = vectorShape == 7 ? 8 : (vectorShape == 8 ? 16 : 32)
      let elementMask = (UInt64(1) << elementBits) - 1
      let element = readLane(0) & elementMask
      var repeated: UInt64 = 0
      var shift: UInt64 = 0
      while shift < 64 {
        repeated |= element << shift
        shift += elementBits
      }
      let active = outputWidth / 8
      let total: UInt64 = vexEncoding ? 8 : 2
      for laneIndex in 0..<total {
        writeLane(laneIndex, laneIndex < active ? repeated : 0)
      }
      return
    }
    if vectorShape >= 11 && vectorShape <= 22 {
      // Packed extending loads. Shape kind zero through five is the same
      // ordering as the opcode low nibble: byte→word, byte→doubleword,
      // byte→quadword, word→doubleword, word→quadword and
      // doubleword→quadword. Shapes 11 through 16 sign-extend and 17
      // through 22 zero-extend. Input elements are packed little-endian in
      // the contiguous device bytes; output elements occupy the same order
      // in the destination lanes, with all lanes above the image width zero
      // exactly as for every other VEX/EVEX vector load.
      let kind = vectorShape <= 16 ? vectorShape - 11 : vectorShape - 17
      let inputBits: UInt64
      let outputBits: UInt64
      switch kind {
      case 0:
        inputBits = 8
        outputBits = 16
      case 1:
        inputBits = 8
        outputBits = 32
      case 2:
        inputBits = 8
        outputBits = 64
      case 3:
        inputBits = 16
        outputBits = 32
      case 4:
        inputBits = 16
        outputBits = 64
      default:
        inputBits = 32
        outputBits = 64
      }
      let inputMask = (UInt64(1) << inputBits) - 1
      let outputMask = outputBits == 64 ? UInt64.max : (UInt64(1) << outputBits) - 1
      let outputPerLane = 64 / outputBits
      let active = outputWidth / 8
      let total: UInt64 = vexEncoding ? 8 : 2
      for laneIndex in 0..<total {
        var lane: UInt64 = 0
        if laneIndex < active {
          for slot in 0..<outputPerLane {
            let elementIndex = laneIndex * outputPerLane + slot
            let inputBit = elementIndex * inputBits
            let inputLane = inputBit / 64
            let inputShift = inputBit % 64
            var element = (readLane(inputLane) >> inputShift) & inputMask
            if vectorShape <= 16,
              element & (UInt64(1) << (inputBits - 1)) != 0
            {
              element |= ~inputMask
            }
            lane |= (element & outputMask) << (slot * outputBits)
          }
        }
        writeLane(laneIndex, lane)
      }
      return
    }
    if vectorShape == 10 {
      // Whole-lane tiled broadcasts. A tile of one, two or four 64-bit
      // memory lanes repeats by lane number through the destination width:
      // destination lane n reads memory lane n modulo the tile lane count.
      // This one shape covers the qword broadcasts as well as the wider
      // floating-point broadcast tiles, whose element typing does not change
      // any transferred bit.
      let tileLanes = width / 8
      let active = outputWidth / 8
      let total: UInt64 = vexEncoding ? 8 : 2
      for laneIndex in 0..<total {
        writeLane(
          laneIndex,
          laneIndex < active ? readLane(laneIndex % tileLanes) : 0)
      }
      return
    }
    let covered: UInt64 = width <= 8 ? 1 : width / 8
    let total: UInt64 = vexEncoding ? 8 : 2
    for laneIndex in 0..<total {
      var value: UInt64 = 0
      if laneIndex < covered {
        value = readLane(laneIndex)
        if laneIndex == 0 {
          if width == 1 { value &= 0xff }
          if width == 2 { value &= 0xffff }
          if width == 4 { value &= 0xffff_ffff }
        }
      }
      writeLane(laneIndex, value)
    }
  }

  /// The exact little-endian memory lanes a vector store publishes. `readLane`
  /// supplies the source register's 8-byte lanes in order; `writeLane`
  /// receives only the lanes covering the access width, zero-padded in their
  /// final partial lane. Whole-image and scalar stores are the low bytes of
  /// the source image, half stores select their one architectural lane, and
  /// the unmasked EVEX VPMOV forms narrow every source element in order —
  /// truncating it or applying the instruction's signed or unsigned
  /// saturation — before packing the smaller elements contiguously.
  public func vectorStoreMemoryLanes(
    lane readLane: (UInt64) -> UInt64, writeLane: (UInt64, UInt64) -> Void
  ) {
    guard vector, write, vectorShape != 0 else { return }
    if vectorShape == 51 || vectorShape == 52 {
      // EVEX 256-bit lane extraction publishes the selected ZMM half as four
      // contiguous little-endian memory lanes.
      let extractionBase = UInt64(vectorShape - 51) * 4
      for laneIndex in 0..<UInt64(4) {
        writeLane(laneIndex, readLane(extractionBase + laneIndex))
      }
      return
    }
    if vectorShape >= 45 && vectorShape <= 48 {
      // VEXTRACTF/I publishes exactly the selected 128-bit lane pair as two
      // contiguous little-endian memory lanes.
      let extractionBase = UInt64(vectorShape - 45) * 2
      writeLane(0, readLane(extractionBase))
      writeLane(1, readLane(extractionBase + 1))
      return
    }
    if vectorShape == 2 || vectorShape == 3 {
      writeLane(0, readLane(UInt64(vectorShape - 2)))
      return
    }
    if vectorShape >= 23 && vectorShape <= 40 {
      let truncating = vectorShape <= 28
      let signedSaturating = vectorShape >= 29 && vectorShape <= 34
      let kind = truncating ? vectorShape - 23
        : (signedSaturating ? vectorShape - 29 : vectorShape - 35)
      let inputBits: UInt64
      let outputBits: UInt64
      switch kind {
      case 0:
        inputBits = 16
        outputBits = 8
      case 1:
        inputBits = 32
        outputBits = 8
      case 2:
        inputBits = 64
        outputBits = 8
      case 3:
        inputBits = 32
        outputBits = 16
      case 4:
        inputBits = 64
        outputBits = 16
      default:
        inputBits = 64
        outputBits = 32
      }
      let inputMask = inputBits == 64 ? UInt64.max : (UInt64(1) << inputBits) - 1
      let outputMask = (UInt64(1) << outputBits) - 1
      let outputPerLane = 64 / outputBits
      let totalElements = width * 8 / outputBits
      let covered = (width + 7) / 8
      for memoryLane in 0..<covered {
        var memory: UInt64 = 0
        for slot in 0..<outputPerLane {
          let elementIndex = memoryLane * outputPerLane + slot
          if elementIndex >= totalElements { break }
          let inputBit = elementIndex * inputBits
          let inputLane = inputBit / 64
          let inputShift = inputBit % 64
          let element = (readLane(inputLane) >> inputShift) & inputMask
          var narrowed = element & outputMask
          if signedSaturating {
            var signedPattern = element
            if element & (UInt64(1) << (inputBits - 1)) != 0 {
              signedPattern |= ~inputMask
            }
            let signedValue = Int64(bitPattern: signedPattern)
            let positiveLimit = Int64(bitPattern: (UInt64(1) << (outputBits - 1)) - 1)
            let negativeLimit = 0 - Int64(bitPattern: UInt64(1) << (outputBits - 1))
            if signedValue > positiveLimit {
              narrowed = UInt64(bitPattern: positiveLimit)
            } else if signedValue < negativeLimit {
              narrowed = UInt64(bitPattern: negativeLimit)
            }
          } else if !truncating, element > outputMask {
            narrowed = outputMask
          }
          memory |= (narrowed & outputMask) << (slot * outputBits)
        }
        writeLane(memoryLane, memory)
      }
      return
    }

    // Every other vector store represented here publishes its source image's
    // low contiguous bytes. Widths below one lane occupy that lane's low
    // bytes; wider images use consecutive lanes.
    let covered = (width + 7) / 8
    for memoryLane in 0..<covered {
      var value = readLane(memoryLane)
      if memoryLane == 0 {
        if width == 1 { value &= 0xff }
        if width == 2 { value &= 0xffff }
        if width == 4 { value &= 0xffff_ffff }
      }
      writeLane(memoryLane, value)
    }
  }
}
