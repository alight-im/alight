// §23.3 rv64 vector-unit state of one stopped vCPU: the length-variable
// surface `RVContextState` reserves for a machine created with the vector
// extension. Set 6 carries only the scalar floating-point file; the vector
// unit's architectural size is fixed per machine rather than per
// architecture, so this surface is parameterized by the machine's vector
// length instead of holding one compile-time word count like the x64
// XSAVE image.
//
// The machine composition fixes `vlenb` (VLEN/8) at creation from host
// evidence and never changes it: a snapshot restores onto a machine of the
// same vector length, because vector register contents have no meaning
// across widths. The zvk closure (`RVGuestFeatures.vectorCrypto`) requires
// VLEN of at least 128 bits for its 128-bit block groups, so 16 bytes is
// the smallest length this state exists for; 8,192 bytes is the
// architecture's largest VLEN encoding. Within those bounds the length is
// any power of two, matching every implementation the extension defines.
//
// Wire layout, in words, for a machine of `vlenb` bytes per vector
// register:
//
//   words 0 ..< vlenb*4     v0...v31 in register order, each register in
//                           vlenb/8 words with its lanes little-endian
//                           (lane byte zero of the architectural register
//                           is the low byte of its first word)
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
public enum RVVectorUnitState {
  /// Control words after the register lanes: vtype, vl, vstart, vcsr.
  public static let controlWords = 4
  /// Smallest vector length in bytes this state exists for: the zvk
  /// closure's 128-bit block group floor.
  public static let minimumVlenb = 16
  /// The architecture's largest VLEN encoding, 65,536 bits, in bytes.
  public static let maximumVlenb = 8192

  /// True when `vlenb` is one machine-fixed vector length: a power of two
  /// inside the closure's bounds. The bounds are exact rather than policy:
  /// below 128 bits the vector-crypto closure this state belongs to has no
  /// defined block groups, and above 65,536 bits no architectural encoding
  /// exists.
  public static func validVlenb(_ vlenb: Int) -> Bool {
    vlenb >= minimumVlenb && vlenb <= maximumVlenb && vlenb & (vlenb - 1) == 0
  }

  /// The surface's exact word count for one machine's vector length.
  /// Each register occupies vlenb/8 words and there are 32 of them.
  public static func wordCount(vlenb: Int) -> Int? {
    guard validVlenb(vlenb) else { return nil }
    return vlenb * 4 + controlWords
  }

  /// Word index of the first control word for a valid length.
  public static func controlBase(vlenb: Int) -> Int {
    vlenb * 4
  }

  /// The state after power-on or reset: every register lane zero, no
  /// vector state configured. A machine that has never run a vector
  /// instruction reads the architectural reset form: vill set, so no
  /// vector instruction state is live, vl and vstart zero, round-to-
  /// nearest-even with no accrued saturation.
  public static func reset(into words: UnsafeMutableBufferPointer<UInt64>, vlenb: Int) {
    precondition(validVlenb(vlenb), "reset vector length outside the closure's bounds")
    precondition(words.count == vlenb * 4 + controlWords)
    for index in words.indices { words[index] = 0 }
    words[vlenb * 4] = 1 << 63
  }

  /// The fixed-point LMUL of one vlmul encoding as (numerator,
  /// denominator), or nil for the reserved encoding 4. Encodings 0...3
  /// are integer multipliers 1, 2, 4 and 8; 5, 6 and 7 are the fractional
  /// multipliers 1/8, 1/4 and 1/2.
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
  /// register: LMUL × VLEN/SEW in elements. Both factors are powers of
  /// two, so the division is exact; a zero result is a combination whose
  /// architectural capacity is below one element, which hardware answers
  /// with vill rather than a valid vtype.
  static func vlmax(vlenb: Int, vsew: UInt64, lmulBits: UInt64) -> UInt64 {
    guard let factor = lmul(lmulBits) else { return 0 }
    let sew = UInt64(8) << vsew
    let bits = UInt64(vlenb) * 8
    guard bits >= sew else { return 0 }
    let elementsPerRegister = bits / sew
    return elementsPerRegister * factor.num / factor.den
  }

  /// True when `state` is one restorable image of a machine of `vlenb`
  /// bytes per vector register whose host evidence offers element widths
  /// up to `elen` bits. `elen` is machine evidence, not restore data: the
  /// zvk closure's element widths never exceed 64, but the surface does
  /// not bake the host profile in because a wider machine restores the
  /// same encodings exactly.
  ///
  /// The exact rules:
  ///
  /// - vill set: the canonical architectural form has every other bit
  ///   zero, and vl is zero because a vtype the machine cannot honour
  ///   carries no vector length. Anything else claims meaning the machine
  ///   never produced.
  /// - vill clear: bits 62...8 are zero, the vlmul encoding is not the
  ///   reserved value 4, SEW (8 << vsew) is within the machine's element
  ///   width evidence, and the encoding's VLMAX is nonzero — a narrower
  ///   combination is one hardware answers with vill, so the valid form
  ///   here would be invented state. vl is then within VLMAX and vstart
  ///   is inside the one envelope every element width shares: an element
  ///   index below vlenb, the capacity of the narrowest SEW. vstart
  ///   couples to the interrupted instruction's own width, which a
  ///   snapshot does not carry; the envelope never admits an index no
  ///   instruction of the machine could reach.
  /// - vcsr carries only its three defined bits: vxsat in bit 0 and the
  ///   two vxrm rounding-mode bits. Every other bit is reserved.
  public static func valid(
    _ state: UnsafeBufferPointer<UInt64>, vlenb: Int, elen: UInt64
  ) -> Bool {
    guard validVlenb(vlenb), elen != 0, elen & (elen - 1) == 0, elen >= 8,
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
    guard vtype & UInt64(0x7fff_ffff_ffff_ff00) == 0 else { return false }
    let vsew = vtype >> 3 & 7
    let lmulBits = vtype & 7
    guard lmul(lmulBits) != nil, UInt64(8) << vsew <= elen else { return false }
    let maximum = vlmax(vlenb: vlenb, vsew: vsew, lmulBits: lmulBits)
    guard maximum != 0, vl <= maximum else { return false }
    return vstart < UInt64(vlenb)
  }
}
