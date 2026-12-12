/// Assessment of the five scalar input words of the train-private
/// `Thread.create` call. The input is valid or malformed as one shape; the
/// public syscall exposes only invalid-argument refusal, so no finer reason is
/// part of the contract.
public enum ThreadCreateScalarAssessment: Equatable, Sendable {
  case valid(ThreadCreateScalarContract)
  case refused
}

/// Canonical scalar geometry of the train-private `Thread.create` input.
///
/// Tarwin §11.3 gives this call five argument words in exact order: entry,
/// argument, user stack base, user stack byte count and thread-control-block
/// address. The argument word is opaque to the kernel. Entry must be nonzero;
/// proving that it names executable user code is the memory and machine
/// owner's work. The geometry the scalar words themselves decide is exact:
/// the stack must be a nonempty overflow-free user extent, at least the
/// architecture-independent 64 KiB guard must fit contiguously below it inside
/// the user range, and the 64-byte control block must be nonzero, 64-byte
/// aligned, wholly inside the user range and disjoint from both stack and
/// guard. Adjacency is not overlap.
///
/// The stack base and size are deliberately byte-granular here. Thread.create
/// names an existing user mapping rather than requesting a fresh allocation,
/// and page granularity is a memory-mapping fact proved by the memory owner,
/// not a fact the five register words can decide. Accessibility, writability,
/// executability, shadow/kernel-stack ownership, machine-frame selection and
/// object admission likewise remain with their owners. This contract
/// centralizes only the scalar facts, so no syscall provider or replacement
/// implementation may restate field order or overlap arithmetic privately.
/// A valid value is immutable evidence for one creation attempt; it does not
/// imply that the user memory remains unchanged after admission.
public struct ThreadCreateScalarContract: Equatable, Sendable {
  public static let argumentCount = 5
  public static let minimumGuardBytes: UInt64 = 64 * 1024
  public static let minimumShadowBytes: UInt64 = 16 * 1024

  /// Nonzero user instruction pointer of the first frame. The memory owner
  /// separately proves executability before machine-context publication.
  public let entry: UInt64
  /// Opaque first-frame argument, passed bit-for-bit.
  public let argument: UInt64
  /// Inclusive low address of the user stack extent.
  public let stackBase: UInt64
  /// Exact nonzero user stack byte count.
  public let stackSize: UInt64
  /// Architectural thread-control-block address. The block extent is 64
  /// bytes; contents are validated separately by `InitialThreadControlBlockWire`.
  public let threadControlBlock: UInt64
  /// Required user shadow-stack payload before page rounding: one eighth of
  /// the user stack rounded up to a byte, at least 16 KiB (Tarwin §11.3).
  public let shadowBytes: UInt64

  /// Exclusive end of the user stack. Range validation proves this addition
  /// cannot overflow.
  public var userStackEnd: UInt64 { stackBase + stackSize }

  // Invariant: callers pass only nonzero byte counts used by the public
  // contract, so no empty range is admitted as containment and no pointer is
  // formed here.
  private static func spanInside(
    _ base: UInt64, bytes: UInt64, range: Range<UInt64>
  ) -> Bool {
    guard bytes != 0, range.lowerBound < range.upperBound,
      base >= range.lowerBound, base < range.upperBound
    else { return false }
    return bytes <= range.upperBound - base
  }

  private static func overlaps(
    _ leftBase: UInt64, _ leftEnd: UInt64, _ rightBase: UInt64, _ rightEnd: UInt64
  ) -> Bool {
    leftBase < rightEnd && rightBase < leftEnd
  }

  /// Validate the scalar shape against the caller's user-address range.
  /// `userRange` is machine evidence: the half-open range whose addresses user
  /// mappings may occupy. Validation is total and allocation-free; malformed
  /// input is refused before any user byte is copied and before creation
  /// authority consumes memory, scheduler, object or job resources.
  public static func assess(
    entry: UInt64,
    argument: UInt64,
    stackBase: UInt64,
    stackSize: UInt64,
    threadControlBlock: UInt64,
    userRange: Range<UInt64>
  ) -> ThreadCreateScalarAssessment {
    guard userRange.lowerBound < userRange.upperBound,
      entry != 0, stackBase != 0, stackSize != 0,
      stackSize <= UInt64.max - stackBase,
      spanInside(stackBase, bytes: stackSize, range: userRange),
      stackBase >= minimumGuardBytes
    else { return .refused }

    let guardBase = stackBase - minimumGuardBytes
    guard spanInside(guardBase, bytes: minimumGuardBytes, range: userRange),
      threadControlBlock != 0, threadControlBlock % 64 == 0,
      spanInside(threadControlBlock, bytes: 64, range: userRange)
    else { return .refused }

    let stackEnd = stackBase + stackSize
    let controlEnd = threadControlBlock + 64
    guard !overlaps(threadControlBlock, controlEnd, guardBase, stackBase),
      !overlaps(threadControlBlock, controlEnd, stackBase, stackEnd)
    else { return .refused }

    // `stackSize` is nonzero, so this is ceiling division by eight without
    // overflow. The result is payload bytes before architecture-page rounding.
    let eighth = (stackSize - 1) / 8 + 1
    let shadow = max(minimumShadowBytes, eighth)
    return .valid(ThreadCreateScalarContract(
      entry: entry,
      argument: argument,
      stackBase: stackBase,
      stackSize: stackSize,
      threadControlBlock: threadControlBlock,
      shadowBytes: shadow))
  }

  /// Validate the exact five copied argument words in wire order. The caller
  /// must have already established `words.count == argumentCount`; this shape
  /// check is repeated here because the contract is the canonical authority
  /// and must fail closed if invoked independently.
  public static func assess(
    words: UnsafeBufferPointer<UInt64>,
    userRange: Range<UInt64>
  ) -> ThreadCreateScalarAssessment {
    guard words.count == argumentCount else { return .refused }
    return assess(
      entry: unsafe words[0],
      argument: unsafe words[1],
      stackBase: unsafe words[2],
      stackSize: unsafe words[3],
      threadControlBlock: unsafe words[4],
      userRange: userRange)
  }

  /// The exact scalar argument words in `Thread.create` order. Composition
  /// uses this projection rather than restating field order when forwarding
  /// a validated creation request to architecture or conformance machinery.
  public var argumentWords: (UInt64, UInt64, UInt64, UInt64, UInt64) {
    (entry, argument, stackBase, stackSize, threadControlBlock)
  }

  private init(
    entry: UInt64,
    argument: UInt64,
    stackBase: UInt64,
    stackSize: UInt64,
    threadControlBlock: UInt64,
    shadowBytes: UInt64
  ) {
    self.entry = entry
    self.argument = argument
    self.stackBase = stackBase
    self.stackSize = stackSize
    self.threadControlBlock = threadControlBlock
    self.shadowBytes = shadowBytes
  }
}
