// §23.3 rv64 vector-unit state of one stopped vCPU: the length-variable
// surface every rv64 machine has because rv64.base contains RVV. Set 6
// carries only the scalar floating-point file; the vector unit's
// architectural size is fixed per machine rather than per
// architecture, so this surface is parameterized by the machine's vector
// length instead of holding one compile-time word count like the x64
// XSAVE image.
//
// The machine composition fixes `vlenb` (VLEN/8) at creation from host
// evidence and never changes it: a snapshot restores onto a machine of the
// same vector length, because vector register contents have no meaning
// across widths. rv64.base selects the single-letter V extension, which
// itself includes Zvl128b, so Tarwin's guest floor is 128 bits (16 bytes);
// the vector architecture's upper bound is 65,536 bits. Embedded Zve
// profiles may use narrower registers, but they are not the rv64.base
// machine this guest surface describes. Element-width evidence then
// supplies the architectural VLEN >= ELEN constraint.
//
// Wire layout, in words, for a machine of `vlenb` bytes per vector
// register:
//
//   words 0 ..< vlenb*4     v0...v31 in register order as one little-endian
//                           byte stream packed into words (lane byte zero of
//                           each architectural register precedes its next
//                           byte)
//   word  vlenb*4           vtype, the architectural encoding: vill in
//                           bit 63, vma in bit 7, vta in bit 6, vsew in
//                           bits 5...3, vlmul in bits 2...0
//   word  vlenb*4 + 1       vl
//   word  vlenb*4 + 2       vstart
//   word  vlenb*4 + 3       vcsr: vxrm in bits 2...1, vxsat in bit 0,
//                           exactly the architectural CSR layout
//
// Validation rejects exactly what the kernel cannot restore or what would
// re-enter the guest with invented meaning. Every register-lane bit
// pattern is architectural data and is stored exactly. The control words
// are constrained because hardware computes them rather than storing
// caller bits blindly: a vtype whose encoding the machine would have
// answered with vill cannot be restored as the valid form it claims, a vl
// above the encoding's VLMAX is not a state vsetvl produces, and reserved
// bits have no meaning to preserve.
extension GuestRegisterSet {
  /// On rv64, the length-variable vector-unit state. rv64.base includes
  /// RVV, so this surface exists independently of the optional vector-crypto
  /// closure. Sets 4, 5 and 6 remain the extended, interrupt-file and scalar
  /// floating-point surfaces. Selector seven is architecture-specific and
  /// names aarch64's separate scalable-vector surface on aarch64. The word
  /// count of this set is machine
  /// evidence rather than an architecture constant, so
  /// the backing answers it through `registerSetWordCount` before any
  /// caller buffer is validated.
  public static let vectorUnit: UInt64 = 7
}

/// Machine-fixed vector-unit evidence of one rv64 guest. `vlenb` is the
/// implementation's VLEN/8 and `elen` its widest supported element width.
/// Both are host facts fixed at machine creation: migration cannot widen or
/// narrow them without changing the meaning of every register lane.
public struct RVVectorUnitConfiguration: Equatable, Sendable {
  public let vlenb: Int
  public let elen: UInt64

  public init?(vlenb: Int, elen: UInt64) {
    guard RVVectorUnitState.validVlenb(vlenb), elen >= 8, elen <= 64,
      elen & (elen - 1) == 0, UInt64(vlenb) * 8 >= elen
    else { return nil }
    self.vlenb = vlenb
    self.elen = elen
  }
}

public enum RVVectorUnitState {
  /// Control words after the register lanes: vtype, vl, vstart, vcsr.
  public static let controlWords = 4
  /// Smallest vector length of the single-letter V extension in bytes:
  /// Zvl128b is part of V, and rv64.base selects V rather than a narrower
  /// embedded Zve profile. The effective floor of a real machine is higher
  /// whenever ELEN requires it.
  public static let minimumVlenb = 16
  /// The architecture's largest VLEN encoding, 65,536 bits, in bytes.
  public static let maximumVlenb = 8192

  /// True when `vlenb` is one machine-fixed vector length encoding for
  /// rv64.base: a power of two no narrower than Zvl128b's 16 bytes and no
  /// wider than the architecture's 65,536-bit cap. VLEN >= ELEN remains a
  /// separate architectural constraint checked with the element evidence
  /// of each image.
  public static func validVlenb(_ vlenb: Int) -> Bool {
    vlenb >= minimumVlenb && vlenb <= maximumVlenb && vlenb & (vlenb - 1) == 0
  }

  /// The surface's exact word count for one machine's vector length.
  /// Thirty-two registers of vlenb bytes each are 32*vlenb bytes, or
  /// vlenb*4 little-endian words, before the control words.
  public static func wordCount(vlenb: Int) -> Int? {
    guard validVlenb(vlenb) else { return nil }
    return vlenb * 4 + controlWords
  }

  /// Word index of the first control word for a valid length.
  public static func controlBase(vlenb: Int) -> Int {
    vlenb * 4
  }

  /// The state after power-on or reset: every register lane zero, vl and
  /// vstart zero, round-to-nearest-even with no accrued saturation. vtype is
  /// zero, the valid e8m1 tail/mask-undisturbed form used by Tarwin's rv64
  /// guest machine context, so the initial state is executable rather than
  /// an illegal-setting special case.
  public static func reset(into words: UnsafeMutableBufferPointer<UInt64>, vlenb: Int) {
    precondition(validVlenb(vlenb), "reset vector length outside the architecture's bounds")
    precondition(words.count == vlenb * 4 + controlWords)
    for index in words.indices { words[index] = 0 }
  }

  /// The base-two LMUL exponent of one vlmul encoding, or nil for the
  /// reserved encoding 4. Encodings 0...3 are multipliers 1, 2, 4 and 8;
  /// 5, 6 and 7 are 1/8, 1/4 and 1/2.
  static func lmulExponent(_ bits: UInt64) -> Int? {
    switch bits {
    case 0: return 0
    case 1: return 1
    case 2: return 2
    case 3: return 3
    case 5: return -3
    case 6: return -2
    case 7: return -1
    default: return nil
    }
  }

  /// The fixed-point LMUL of one vlmul encoding as (numerator,
  /// denominator), or nil for the reserved encoding 4.
  static func lmul(_ bits: UInt64) -> (num: UInt64, den: UInt64)? {
    switch bits {
    case 0: return (1, 1)
    case 1: return (2, 1)
    case 2: return (4, 1)
    case 3: return (8, 1)
    case 5: return (1, 8)
    case 6: return (1, 4)
    case 7: return (1, 2)
    default: return nil
    }
  }

  /// VLMAX of one valid-form vtype on a machine of `vlenb` bytes per
  /// register: LMUL × VLEN/SEW in elements. The multiplication is part of
  /// the architecture's ratio, not an operation performed only after an
  /// element count has been formed from one register: an eight-register
  /// group of a 32-bit machine does hold four 64-bit elements even though
  /// one register alone cannot. Every factor is a power of two and the
  /// bounded values cannot overflow, so the exact whole-group capacity is
  /// one integer division. A zero result is a combination whose
  /// architectural capacity is below one element, which hardware answers
  /// with vill rather than a valid vtype.
  static func vlmax(vlenb: Int, vsew: UInt64, lmulBits: UInt64) -> UInt64 {
    guard let factor = lmul(lmulBits) else { return 0 }
    let sew = UInt64(8) << vsew
    let groupBits = UInt64(vlenb) * 8 * factor.num
    return groupBits / (sew * factor.den)
  }

  /// True when `state` is one restorable image of a machine of `vlenb`
  /// bytes per vector register whose host evidence offers element widths
  /// up to `elen` bits. `elen` is machine evidence, not restore data:
  /// Tarwin's rv64 vector evidence admits the architectural power-of-two
  /// widths 8 through 64 bits.
  ///
  /// The exact rules:
  ///
  /// - vill set: the canonical architectural form has every other bit
  ///   zero, and vl is zero because a vtype the machine cannot honour
  ///   carries no vector length. Anything else claims meaning the machine
  ///   never produced.
  /// - vill clear: bits 62...8 are zero, SEW is one of the four defined
  ///   encodings (8, 16, 32 or 64 bits), the vlmul encoding is not the
  ///   reserved value 4, and SEW is no wider than LMUL times ELEN — the
  ///   architectural constraint that makes a fractional register group
  ///   unable to hold even one element illegal independently of VLEN.
  ///   The encoding's VLMAX must also be nonzero. vl is then within
  ///   VLMAX and vstart below VLMAX, the only element indexes the
  ///   current configuration can architecturally produce.
  /// - vcsr carries only its three defined bits: vxsat in bit 0 and the
  ///   two vxrm rounding-mode bits. Every other bit is reserved.
  public static func valid(
    _ state: UnsafeBufferPointer<UInt64>, vlenb: Int, elen: UInt64
  ) -> Bool {
    guard validVlenb(vlenb), elen >= 8, elen <= 64, elen & (elen - 1) == 0,
      UInt64(vlenb) * 8 >= elen,
      state.count == vlenb * 4 + controlWords
    else { return false }
    let base = vlenb * 4
    let vtype = state[base]
    let vl = state[base + 1]
    let vstart = state[base + 2]
    let vcsr = state[base + 3]
    guard vcsr & ~UInt64(7) == 0 else { return false }
    if vtype >> 63 != 0 {
      return vtype == UInt64(1) << 63 && vl == 0 && vstart == 0
    }
    guard vtype >> 8 == 0 else { return false }
    let vsew = vtype >> 3 & 7
    let lmulBits = vtype & 7
    guard vsew <= 3, let exponent = lmulExponent(lmulBits) else { return false }
    let sewLog2 = 3 + Int(vsew)
    let elenLog2 = elen.trailingZeroBitCount
    guard sewLog2 <= elenLog2 + exponent else { return false }
    let maximum = vlmax(vlenb: vlenb, vsew: vsew, lmulBits: lmulBits)
    guard maximum != 0, vl <= maximum else { return false }
    return vstart < maximum
  }
}
