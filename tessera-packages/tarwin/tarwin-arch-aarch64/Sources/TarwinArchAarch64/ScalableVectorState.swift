/// Dynamic storage layout for a lazy non-streaming SVE z/p/FFR image.
///
/// Tarwin cannot choose one compile-time SVE state size: implementations may
/// use any architectural vector length from 128 through 2,048 bits. The image
/// carries its byte vector length in the first word so restore on a CPU whose
/// current length differs fails closed instead of truncating or reinterpreting
/// state. Bytes 8...63 are reserved zero; z0...z31 begin at byte 64, followed
/// by p0...p15 and then FFR. FPCR, FPSR and the low 128 bits of the vector
/// registers remain the eager ordinary floating-point machine-frame state;
/// this image is the additional lazy unit state named by §12.10.
///
/// The layout is for non-streaming SVE state only. Streaming-mode z/p state
/// and SVCR/ZA/ZT belong to the SME composition; these helpers deliberately
/// do not infer that mode transition.
public enum ArmSVEStateLayout {
  public static let vectorLengthOffset = 0
  public static let reservedOffset = 8
  public static let headerBytes = 64
  public static let z0Offset = 64
  public static let alignment = 16
  public static let minimumVectorLengthBytes: UInt64 = 16
  public static let maximumVectorLengthBytes: UInt64 = 256
  public static let vectorLengthGranularityBytes: UInt64 = 16

  public static func validVectorLengthBytes(_ bytes: UInt64) -> Bool {
    bytes >= minimumVectorLengthBytes && bytes <= maximumVectorLengthBytes
      && bytes % vectorLengthGranularityBytes == 0
  }

  /// Bytes occupied by all thirty-two z registers at one vector length.
  public static func zBytes(vectorLengthBytes bytes: UInt64) -> UInt64? {
    guard validVectorLengthBytes(bytes) else { return nil }
    return bytes * 32
  }

  /// Bytes in one predicate register or FFR at one vector length.
  public static func predicateBytes(vectorLengthBytes bytes: UInt64) -> UInt64? {
    guard validVectorLengthBytes(bytes) else { return nil }
    return bytes / 8
  }

  public static func predicatesOffset(vectorLengthBytes bytes: UInt64) -> Int? {
    guard let zBytes = zBytes(vectorLengthBytes: bytes),
      zBytes <= UInt64(Int.max) - UInt64(z0Offset)
    else { return nil }
    return z0Offset + Int(zBytes)
  }

  public static func ffrOffset(vectorLengthBytes bytes: UInt64) -> Int? {
    guard let predicates = predicatesOffset(vectorLengthBytes: bytes),
      let predicateBytes = predicateBytes(vectorLengthBytes: bytes),
      predicateBytes <= UInt64(Int.max / 16)
    else { return nil }
    let allPredicates = predicateBytes * 16
    guard allPredicates <= UInt64(Int.max - predicates) else { return nil }
    return predicates + Int(allPredicates)
  }

  /// Complete image bytes:
  /// `64 + 32*vl + 17*(vl/8)`, where `vl` is the vector length in bytes.
  public static func size(vectorLengthBytes bytes: UInt64) -> Int? {
    guard let ffr = ffrOffset(vectorLengthBytes: bytes),
      let predicateBytes = predicateBytes(vectorLengthBytes: bytes),
      predicateBytes <= UInt64(Int.max - ffr)
    else { return nil }
    return ffr + Int(predicateBytes)
  }

  public static func validStorage(address: UInt64, count: Int, vectorLengthBytes bytes: UInt64) -> Bool {
    guard address != 0, address & UInt64(alignment - 1) == 0,
      let size = size(vectorLengthBytes: bytes)
    else { return false }
    return count >= size
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_sve_vector_length")
  private func readSVEVectorLength() -> UInt64

  @_extern(c, "tarwin_aarch64_sve_save")
  private func sveSave(_ storage: UInt64, _ count: UInt64) -> UInt64

  @_extern(c, "tarwin_aarch64_sve_restore")
  private func sveRestore(_ storage: UInt64, _ count: UInt64) -> UInt64

  /// Current non-streaming scalable-vector length in bytes. Valid only after
  /// machine-wide SVE evidence and while the calling lane is not in streaming
  /// mode; vector-length control policy remains with the scheduler composition.
  public func armSVEVectorLengthBytes() -> UInt64 {
    readSVEVectorLength()
  }

  /// Save the live non-streaming z0...z31, p0...p15 and FFR state into
  /// pinned private kernel storage. The scheduler must already own interrupt
  /// exclusion, the live user lane and proof that the lane is not executing in
  /// SME streaming mode. This primitive performs the exact architectural copy;
  /// first-use admission and switch-mask migration remain composition policy.
  @unsafe public func saveArmSVEState(storage: UInt64, count: Int) -> Bool {
    let vectorLength = armSVEVectorLengthBytes()
    guard ArmSVEStateLayout.validStorage(
      address: storage, count: count, vectorLengthBytes: vectorLength)
    else { return false }
    return sveSave(storage, UInt64(count)) == 1
  }

  /// Restore one image previously produced by `saveArmSVEState` on this same
  /// vector-length machine. A length or reserved-header mismatch is refusal,
  /// never truncation. The caller must restore before the owning user lane can
  /// execute and must not use this primitive for streaming-mode SME state.
  @unsafe public func restoreArmSVEState(storage: UInt64, count: Int) -> Bool {
    let vectorLength = armSVEVectorLengthBytes()
    guard ArmSVEStateLayout.validStorage(
      address: storage, count: count, vectorLengthBytes: vectorLength)
    else { return false }
    return sveRestore(storage, UInt64(count)) == 1
  }
#endif
