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

  @_semantics("tarwin.context.any")
  public static func validVectorLengthBytes(_ bytes: UInt64) -> Bool {
    bytes >= minimumVectorLengthBytes && bytes <= maximumVectorLengthBytes
      && bytes % vectorLengthGranularityBytes == 0
  }

  /// Bytes occupied by all thirty-two z registers at one vector length.
  @_semantics("tarwin.context.any")
  public static func zBytes(vectorLengthBytes bytes: UInt64) -> UInt64? {
    guard validVectorLengthBytes(bytes) else { return nil }
    return bytes * 32
  }

  /// Bytes in one predicate register or FFR at one vector length.
  @_semantics("tarwin.context.any")
  public static func predicateBytes(vectorLengthBytes bytes: UInt64) -> UInt64? {
    guard validVectorLengthBytes(bytes) else { return nil }
    return bytes / 8
  }

  @_semantics("tarwin.context.any")
  public static func predicatesOffset(vectorLengthBytes bytes: UInt64) -> Int? {
    guard let zBytes = zBytes(vectorLengthBytes: bytes),
      zBytes <= UInt64(Int.max) - UInt64(z0Offset)
    else { return nil }
    return z0Offset + Int(zBytes)
  }

  @_semantics("tarwin.context.any")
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
  @_semantics("tarwin.context.any")
  public static func size(vectorLengthBytes bytes: UInt64) -> Int? {
    guard let ffr = ffrOffset(vectorLengthBytes: bytes),
      let predicateBytes = predicateBytes(vectorLengthBytes: bytes),
      predicateBytes <= UInt64(Int.max - ffr)
    else { return nil }
    return ffr + Int(predicateBytes)
  }

  @_semantics("tarwin.context.any")
  public static func validStorage(address: UInt64, count: Int, vectorLengthBytes bytes: UInt64) -> Bool {
    guard address != 0, address & UInt64(alignment - 1) == 0,
      let size = size(vectorLengthBytes: bytes)
    else { return false }
    return count >= size
  }
}

/// Architectural SVCR state. Only SM (bit 0) and ZA (bit 1) are defined for
/// the SME2 profile Tarwin exposes; every other bit is outside the exact
/// per-thread state and is rejected rather than normalized.
public struct ArmSMEStatusControl: OptionSet, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  public static let streamingMode = Self(rawValue: 1)
  public static let za = Self(rawValue: 2)
  public static let architecturalMask = Self(rawValue: 3)

  @_semantics("tarwin.context.any")
  public static func exactly(_ rawValue: UInt64) -> Self? {
    rawValue & ~Self.architecturalMask.rawValue == 0 ? Self(rawValue: rawValue) : nil
  }
}

/// Dynamic storage layout for streaming-mode z/p state. The layout matches
/// the non-streaming SVE image except that it has no FFR: Tarwin exposes SME2
/// with SMCR.FA64 disabled, so FFR is not architectural streaming-mode state.
public enum ArmStreamingSVEStateLayout {
  public static let vectorLengthOffset = 0
  public static let reservedOffset = 8
  public static let headerBytes = 64
  public static let z0Offset = 64
  public static let alignment = 16

  @_semantics("tarwin.context.any")
  public static func zBytes(vectorLengthBytes bytes: UInt64) -> UInt64? {
    ArmSVEStateLayout.zBytes(vectorLengthBytes: bytes)
  }

  @_semantics("tarwin.context.any")
  public static func predicateBytes(vectorLengthBytes bytes: UInt64) -> UInt64? {
    ArmSVEStateLayout.predicateBytes(vectorLengthBytes: bytes)
  }

  @_semantics("tarwin.context.any")
  public static func predicatesOffset(vectorLengthBytes bytes: UInt64) -> Int? {
    ArmSVEStateLayout.predicatesOffset(vectorLengthBytes: bytes)
  }

  /// Complete image bytes: `64 + 32*svl + 16*(svl/8)`.
  @_semantics("tarwin.context.any")
  public static func size(vectorLengthBytes bytes: UInt64) -> Int? {
    guard let predicates = predicatesOffset(vectorLengthBytes: bytes),
      let predicateBytes = predicateBytes(vectorLengthBytes: bytes),
      predicateBytes <= UInt64(Int.max / 16)
    else { return nil }
    let allPredicates = predicateBytes * 16
    guard allPredicates <= UInt64(Int.max - predicates) else { return nil }
    return predicates + Int(allPredicates)
  }

  @_semantics("tarwin.context.any")
  public static func validStorage(address: UInt64, count: Int, vectorLengthBytes bytes: UInt64) -> Bool {
    guard address != 0, address & UInt64(alignment - 1) == 0,
      let size = size(vectorLengthBytes: bytes)
    else { return false }
    return count >= size
  }
}

/// Dynamic storage layout for the SME ZA matrix and SME2 ZT0 lookup table.
/// Byte zero carries the streaming vector length in bytes, bytes 8...63 are
/// reserved zero, ZA begins at byte 64, and the fixed 64-byte ZT0 image
/// follows the square matrix. The complete size is `128 + svl*svl` bytes.
public enum ArmSMEZAStateLayout {
  public static let vectorLengthOffset = 0
  public static let reservedOffset = 8
  public static let headerBytes = 64
  public static let zaOffset = 64
  public static let zt0Bytes = 64
  public static let alignment = 16

  @_semantics("tarwin.context.any")
  public static func zaBytes(vectorLengthBytes bytes: UInt64) -> UInt64? {
    guard ArmSVEStateLayout.validVectorLengthBytes(bytes) else { return nil }
    return bytes * bytes
  }

  @_semantics("tarwin.context.any")
  public static func zt0Offset(vectorLengthBytes bytes: UInt64) -> Int? {
    guard let zaBytes = zaBytes(vectorLengthBytes: bytes),
      zaBytes <= UInt64(Int.max) - UInt64(zaOffset)
    else { return nil }
    return zaOffset + Int(zaBytes)
  }

  @_semantics("tarwin.context.any")
  public static func size(vectorLengthBytes bytes: UInt64) -> Int? {
    guard let zt0 = zt0Offset(vectorLengthBytes: bytes),
      zt0 <= Int.max - zt0Bytes
    else { return nil }
    return zt0 + zt0Bytes
  }

  @_semantics("tarwin.context.any")
  public static func validStorage(address: UInt64, count: Int, vectorLengthBytes bytes: UInt64) -> Bool {
    guard address != 0, address & UInt64(alignment - 1) == 0,
      let size = size(vectorLengthBytes: bytes)
    else { return false }
    return count >= size
  }
}

/// SMCR control bits beyond the length field. Tarwin exposes SME2's ZT0
/// state and deliberately does not expose streaming FA64: leaving FA64 clear
/// makes the streaming mode z/p register file exact without an FFR component.
public enum ArmSMEStreamingControl {
  public static let fa64Mask: UInt64 = UInt64(1) << 31
  public static let ezt0Mask: UInt64 = UInt64(1) << 30

  @_semantics("tarwin.context.any")
  public static func fa64Enabled(_ smcr: UInt64) -> Bool { smcr & fa64Mask != 0 }
  @_semantics("tarwin.context.any")
  public static func zt0Enabled(_ smcr: UInt64) -> Bool { smcr & ezt0Mask != 0 }

  /// Construct Tarwin's SME2 SMCR value for one machine-wide streaming
  /// length. All unrelated implementation bits are preserved exactly, ZT0 is
  /// enabled because it is saved as SME2 lazy state, and FA64 is forced off as
  /// the documented streaming-state boundary.
  @_semantics("tarwin.context.any")
  public static func tarwinSMCRValue(
    current: UInt64, vectorLengthBits bits: UInt16, maximumImplementedBits: UInt16
  ) -> UInt64? {
    guard let lengthValue = armSMCREL2Value(
      current: current, vectorLengthBits: bits, maximumImplementedBits: maximumImplementedBits)
    else { return nil }
    return (lengthValue | ezt0Mask) & ~fa64Mask
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_sve_vector_length")
  @_semantics("tarwin.context.any")
  private func readSVEVectorLength() -> UInt64

  @_extern(c, "tarwin_aarch64_sve_save")
  @_semantics("tarwin.context.any")
  private func sveSave(_ storage: UInt64, _ count: UInt64) -> UInt64

  @_extern(c, "tarwin_aarch64_sve_restore")
  @_semantics("tarwin.context.any")
  private func sveRestore(_ storage: UInt64, _ count: UInt64) -> UInt64

  /// Current non-streaming scalable-vector length in bytes. Valid only after
  /// machine-wide SVE evidence and while the calling lane is not in streaming
  /// mode; vector-length control policy remains with the scheduler composition.
  @_semantics("tarwin.context.any")
  public func armSVEVectorLengthBytes() -> UInt64 {
    readSVEVectorLength()
  }

  /// Save the live non-streaming z0...z31, p0...p15 and FFR state into
  /// pinned private kernel storage. The scheduler must already own interrupt
  /// exclusion, the live user lane and proof that the lane is not executing in
  /// SME streaming mode. This primitive performs the exact architectural copy;
  /// first-use admission and switch-mask migration remain composition policy.
  @_semantics("tarwin.context.any")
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
  @_semantics("tarwin.context.any")
  @unsafe public func restoreArmSVEState(storage: UInt64, count: Int) -> Bool {
    let vectorLength = armSVEVectorLengthBytes()
    guard ArmSVEStateLayout.validStorage(
      address: storage, count: count, vectorLengthBytes: vectorLength)
    else { return false }
    return sveRestore(storage, UInt64(count)) == 1
  }

  @_extern(c, "tarwin_aarch64_sme_svcr_read")
  @_semantics("tarwin.context.any")
  private func readSMEStatusControlRaw() -> UInt64

  @_extern(c, "tarwin_aarch64_sme_svcr_write")
  @_semantics("tarwin.context.any")
  private func writeSMEStatusControlRaw(_ value: UInt64) -> UInt64

  @_extern(c, "tarwin_aarch64_streaming_sve_vector_length")
  @_semantics("tarwin.context.any")
  private func readStreamingSVEVectorLength() -> UInt64

  @_extern(c, "tarwin_aarch64_streaming_sve_save")
  @_semantics("tarwin.context.any")
  private func streamingSVESave(_ storage: UInt64, _ count: UInt64) -> UInt64

  @_extern(c, "tarwin_aarch64_streaming_sve_restore")
  @_semantics("tarwin.context.any")
  private func streamingSVERestore(_ storage: UInt64, _ count: UInt64) -> UInt64

  @_extern(c, "tarwin_aarch64_sme_za_save")
  @_semantics("tarwin.context.any")
  private func smeZASave(_ storage: UInt64, _ count: UInt64) -> UInt64

  @_extern(c, "tarwin_aarch64_sme_za_restore")
  @_semantics("tarwin.context.any")
  private func smeZARestore(_ storage: UInt64, _ count: UInt64) -> UInt64

  /// Read the live architectural SVCR value. Valid only after machine-wide
  /// SME evidence. Unknown upper bits are preserved for the caller to reject;
  /// this helper does not invent a mode transition.
  @_semantics("tarwin.context.any")
  @unsafe public func armSMEReadStatusControlRaw() -> UInt64 {
    readSMEStatusControlRaw()
  }

  /// Publish exactly SM/ZA in SVCR. Any other bit is refusal without a write.
  /// The caller must already have saved any outgoing ZA/ZT and streaming lane
  /// state that the transition could destroy. After this publication it must
  /// restore incoming ZA/ZT state before any streaming z/p image, because an
  /// SM transition can change the architectural vector lane.
  @_semantics("tarwin.context.any")
  @unsafe public func armSMEWriteStatusControl(_ value: ArmSMEStatusControl) -> Bool {
    guard ArmSMEStatusControl.exactly(value.rawValue) != nil else { return false }
    return writeSMEStatusControlRaw(value.rawValue) == 1
  }

  /// Current streaming scalable-vector length in bytes. Valid only after
  /// machine-wide SME evidence; the value is architectural evidence even when
  /// the lane is not presently in streaming mode.
  @_semantics("tarwin.context.any")
  @unsafe public func armStreamingSVEVectorLengthBytes() -> UInt64 {
    readStreamingSVEVectorLength()
  }

  /// Save live streaming-mode z0...z31 and p0...p15 state. The assembly
  /// refuses the call unless PSTATE.SM is active and SMCR.FA64 is clear, so an
  /// FFR-bearing or non-streaming lane can never be mislabeled as this image.
  // Invariant: Reads the streaming vector length from the CPU's own control
  // register, which dereferences nothing; the storage address is validated
  // against that length before the assembly routine touches it, and the caller
  // of this `@unsafe` function owns that storage.
  @_semantics("tarwin.context.any")
  @unsafe public func saveArmStreamingSVEState(storage: UInt64, count: Int) -> Bool {
    let vectorLength = unsafe armStreamingSVEVectorLengthBytes()
    guard ArmStreamingSVEStateLayout.validStorage(
      address: storage, count: count, vectorLengthBytes: vectorLength)
    else { return false }
    return streamingSVESave(storage, UInt64(count)) == 1
  }

  /// Restore one streaming z/p image after the incoming thread's SVCR.SM bit
  /// has been published. Length and reserved-header mismatches are refusal,
  /// never truncation.
  // Invariant: Reads the streaming vector length from the CPU's own control
  // register, which dereferences nothing; the storage address is validated
  // against that length before the assembly routine touches it, and the caller
  // of this `@unsafe` function owns that storage.
  @_semantics("tarwin.context.any")
  @unsafe public func restoreArmStreamingSVEState(storage: UInt64, count: Int) -> Bool {
    let vectorLength = unsafe armStreamingSVEVectorLengthBytes()
    guard ArmStreamingSVEStateLayout.validStorage(
      address: storage, count: count, vectorLengthBytes: vectorLength)
    else { return false }
    return streamingSVERestore(storage, UInt64(count)) == 1
  }

  /// Save live ZA and ZT0 state. The assembly refuses unless PSTATE.ZA is
  /// active and SMCR.EZT0 exposes ZT0; inactive ZA has no matrix state to copy.
  // Invariant: Reads the streaming vector length from the CPU's own control
  // register, which dereferences nothing; the storage address is validated
  // against that length before the assembly routine touches it, and the caller
  // of this `@unsafe` function owns that storage.
  @_semantics("tarwin.context.any")
  @unsafe public func saveArmSMEZAState(storage: UInt64, count: Int) -> Bool {
    let vectorLength = unsafe armStreamingSVEVectorLengthBytes()
    guard ArmSMEZAStateLayout.validStorage(
      address: storage, count: count, vectorLengthBytes: vectorLength)
    else { return false }
    return smeZASave(storage, UInt64(count)) == 1
  }

  /// Restore one ZA/ZT0 image after the incoming thread's SVCR.ZA bit has
  /// been published. If publication newly enabled ZA, the architecture's
  /// zero-filled matrix is completely overwritten by this exact image.
  // Invariant: Reads the streaming vector length from the CPU's own control
  // register, which dereferences nothing; the storage address is validated
  // against that length before the assembly routine touches it, and the caller
  // of this `@unsafe` function owns that storage.
  @_semantics("tarwin.context.any")
  @unsafe public func restoreArmSMEZAState(storage: UInt64, count: Int) -> Bool {
    let vectorLength = unsafe armStreamingSVEVectorLengthBytes()
    guard ArmSMEZAStateLayout.validStorage(
      address: storage, count: count, vectorLengthBytes: vectorLength)
    else { return false }
    return smeZARestore(storage, UInt64(count)) == 1
  }
#endif
