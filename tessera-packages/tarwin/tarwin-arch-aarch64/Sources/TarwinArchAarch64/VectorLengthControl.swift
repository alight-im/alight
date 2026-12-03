/// SVE/SME vector-length control encodings.
///
/// ZCR_ELx.LEN and SMCR_ELx.LEN are four-bit quadwords-minus-one fields: zero
/// selects 128 bits and fifteen selects the architectural maximum of 2,048
/// bits. Tarwin's VHE host composition programs the EL2 registers for host
/// user threads after proving the optional unit machine-wide. The EL2 value
/// also constrains lower-exception-level guests; virtual-machine policy is
/// the hypervisor composition's separate boundary.
public enum ArmScalableVectorLength {
  public static let minimumBits: UInt16 = 128
  public static let architecturalMaximumBits: UInt16 = 2048
  public static let granularityBits: UInt16 = 128
  public static let fieldMask: UInt64 = 0xf

  /// Encode a length in bits. The implementation maximum is separate machine
  /// evidence: an implementation can support any architectural length up to
  /// 2,048 bits, and composition must constrain or reject the requested value
  /// before publishing this encoding. Returning nil for a non-multiple avoids
  /// relying on implementation-defined effective-length reduction.
  @_semantics("tarwin.context.any")
  public static func encoding(forBits bits: UInt16) -> UInt64? {
    guard bits >= minimumBits, bits <= architecturalMaximumBits,
      bits % granularityBits == 0
    else { return nil }
    return UInt64(bits / granularityBits - 1)
  }

  /// Decode exactly the architectural field value. Reserved upper bits are
  /// not part of the length and must be supplied separately by the caller.
  @_semantics("tarwin.context.any")
  public static func bits(forEncoding encoding: UInt64) -> UInt16? {
    guard encoding <= fieldMask else { return nil }
    return (UInt16(encoding) + 1) * granularityBits
  }
}

/// Replace only ZCR_EL2.LEN, preserving every other bit read from hardware.
/// The register currently has no other defined control fields; preserving
/// unknown bits is deliberate fail-closed composition behavior rather than
/// inventing a reset value. `maximumImplementedBits` is machine-wide evidence
/// intersected across CPUs. The result is nil when either bound is not an
/// exact architectural length or the request exceeds the implementation.
@_semantics("tarwin.context.any")
public func armZCREL2Value(
  current: UInt64, vectorLengthBits bits: UInt16, maximumImplementedBits: UInt16
) -> UInt64? {
  guard let encoding = ArmScalableVectorLength.encoding(forBits: bits),
    ArmScalableVectorLength.encoding(forBits: maximumImplementedBits) != nil,
    bits <= maximumImplementedBits
  else { return nil }
  return current & ~ArmScalableVectorLength.fieldMask | encoding
}

/// Replace only SMCR_EL2.LEN. FA64, EZT0 and implementation-defined upper
/// state are preserved exactly; enabling those capabilities is a separate
/// feature decision and must never be hidden inside vector-length selection.
@_semantics("tarwin.context.any")
public func armSMCREL2Value(
  current: UInt64, vectorLengthBits bits: UInt16, maximumImplementedBits: UInt16
) -> UInt64? {
  guard let encoding = ArmScalableVectorLength.encoding(forBits: bits),
    ArmScalableVectorLength.encoding(forBits: maximumImplementedBits) != nil,
    bits <= maximumImplementedBits
  else { return nil }
  return current & ~ArmScalableVectorLength.fieldMask | encoding
}

/// Decode the length field of a ZCR/SMCR value. The result is the encoded
/// architectural length. Hardware can report an effective length smaller
/// than an unsupported written value, so this helper is evidence only when
/// paired with the write/read witness used by composition.
@_semantics("tarwin.context.any")
public func armScalableVectorLengthBits(controlValue: UInt64) -> UInt16 {
  UInt16((controlValue & ArmScalableVectorLength.fieldMask) + 1)
    * ArmScalableVectorLength.granularityBits
}
