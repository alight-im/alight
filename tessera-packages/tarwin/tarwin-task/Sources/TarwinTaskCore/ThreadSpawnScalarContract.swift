/// Assessment of the three scalar input words of the fused `Thread.spawn`
/// call. The input is valid or malformed as one shape; the public syscall
/// exposes only invalid-argument refusal, so no finer reason is part of the
/// contract.
public enum ThreadSpawnScalarAssessment: Equatable, Sendable {
  case valid(ThreadSpawnScalarContract)
  case refused
}

/// Canonical scalar geometry of the fused `Thread.spawn` input.
///
/// LibTessera's fused spawn fast path gives the kernel three argument words
/// in exact order: first-frame entry, opaque first-frame argument and the
/// user address of the fixed 40-byte version-one `ThreadOptions` record.
/// The scalar words decide only that the entry is nonzero and that the fixed
/// record is one byte-granular, overflow-free extent wholly inside the
/// caller's user range. Whether the entry names executable user code and
/// whether either memory extent is accessible are memory/machine proofs; the
/// option bytes, diagnostic name, default sizes, QoS, flags and layout are
/// validated later by `ThreadSpawnOptionsWire` and `ThreadSpawnLayout`.
///
/// The options address is deliberately byte-granular, with no alignment
/// requirement. Public input records are copied byte-wise before parsing, and
/// alignment would be an architecture-private restatement rather than a fact
/// in the three scalar words. A valid value is immutable evidence for one
/// spawn attempt; it does not pin or otherwise stabilize the user memory it
/// names.
public struct ThreadSpawnScalarContract: Equatable, Sendable {
  public static let argumentCount = 3

  /// Nonzero user instruction pointer of the first frame. Executability is
  /// proved separately by the memory and machine owners before publication.
  public let entry: UInt64
  /// Opaque first-frame argument, passed bit-for-bit.
  public let argument: UInt64
  /// Base of the fixed copied `ThreadOptions` record.
  public let optionsAddress: UInt64
  /// Exact byte count of that fixed record. This is always
  /// `ThreadSpawnOptionsWire.byteCount`; carrying it here makes the extent
  /// arithmetic explicit without allowing a caller-selected size.
  public var optionsByteCount: UInt64 { UInt64(ThreadSpawnOptionsWire.byteCount) }
  /// Exclusive end of the fixed options record. Validation proves this
  /// addition cannot overflow.
  public let optionsEnd: UInt64

  /// Validate the scalar shape against the caller's user-address range.
  /// `userRange` is machine evidence: the half-open range whose addresses
  /// user mappings may occupy. Validation is total and allocation-free;
  /// malformed input is refused before any user byte is copied and before
  /// spawn authority consumes memory, scheduler, object or job resources.
  public static func assess(
    entry: UInt64,
    argument: UInt64,
    optionsAddress: UInt64,
    userRange: Range<UInt64>
  ) -> ThreadSpawnScalarAssessment {
    let bytes = UInt64(ThreadSpawnOptionsWire.byteCount)
    guard userRange.lowerBound < userRange.upperBound,
      entry != 0,
      optionsAddress >= userRange.lowerBound,
      optionsAddress < userRange.upperBound,
      bytes <= userRange.upperBound - optionsAddress
    else { return .refused }
    return .valid(ThreadSpawnScalarContract(
      entry: entry,
      argument: argument,
      optionsAddress: optionsAddress,
      optionsEnd: optionsAddress + bytes))
  }

  /// Validate the exact three copied argument words in wire order. The
  /// caller must have already established `words.count == argumentCount`;
  /// this shape check is repeated here because the contract is the canonical
  /// authority and must fail closed if invoked independently.
  public static func assess(
    words: UnsafeBufferPointer<UInt64>,
    userRange: Range<UInt64>
  ) -> ThreadSpawnScalarAssessment {
    guard words.count == argumentCount else { return .refused }
    return assess(
      entry: unsafe words[0],
      argument: unsafe words[1],
      optionsAddress: unsafe words[2],
      userRange: userRange)
  }

  /// The exact scalar argument words in `Thread.spawn` order. Composition
  /// uses this projection rather than restating field order when forwarding
  /// a validated spawn request to architecture or conformance machinery.
  public var argumentWords: (UInt64, UInt64, UInt64) {
    (entry, argument, optionsAddress)
  }

  private init(entry: UInt64, argument: UInt64, optionsAddress: UInt64, optionsEnd: UInt64) {
    self.entry = entry
    self.argument = argument
    self.optionsAddress = optionsAddress
    self.optionsEnd = optionsEnd
  }
}
