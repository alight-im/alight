/// Fixed bitmap of Tarwin dense logical processor numbers on aarch64.
///
/// VMID retirement evidence is machine-wide even though every stage-two TLB
/// operation executes on one CPU. Storage and inspection are bounded by
/// Tarwin's fixed logical-processor ceiling, never by the amount of guest
/// history. Sparse MPIDR affinity values are translated by boot composition
/// before reaching this type.
public struct ArmProcessorBitmap: Equatable, Sendable {
  private var words: InlineArray<64, UInt64> = .init(repeating: 0)

  /// An empty processor population.
  @_semantics("tarwin.context.any")
  public init() {}

  /// The contiguous dense processor population `0..<count`, bounded by
  /// Tarwin's logical-processor ceiling.
  @_semantics("tarwin.context.any")
  public init?(contiguousProcessorCount count: UInt64) {
    guard count <= ArmLogicalProcessor.limit else { return nil }
    var index: UInt64 = 0
    while index < count {
      _ = insert(index)
      index += 1
    }
  }

  @_semantics("tarwin.context.any")
  private func location(_ processor: UInt64) -> (word: Int, bit: UInt64)? {
    guard ArmLogicalProcessor.valid(processor) else { return nil }
    return (Int(processor / 64), UInt64(1) << (processor & 63))
  }

  /// Exact whole-bitmap equality. `InlineArray` does not synthesize this
  /// conformance yet, while equality is architectural evidence rather than a
  /// comparison of only the low populated bits.
  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    for index in 0..<64 {
      guard left.words[index] == right.words[index] else { return false }
    }
    return true
  }

  /// Whether `processor` is present. Invalid logical processors are absent.
  @_semantics("tarwin.context.any")
  public func contains(_ processor: UInt64) -> Bool {
    guard let location = location(processor) else { return false }
    return words[location.word] & location.bit != 0
  }

  /// Add a valid logical processor. Membership is idempotent; false means
  /// the processor number itself is outside Tarwin's dense machine namespace.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func insert(_ processor: UInt64) -> Bool {
    guard let location = location(processor) else { return false }
    words[location.word] |= location.bit
    return true
  }

  /// Remove a valid logical processor. Removal is idempotent; false means
  /// the processor number itself is invalid.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func remove(_ processor: UInt64) -> Bool {
    guard let location = location(processor) else { return false }
    words[location.word] &= ~location.bit
    return true
  }

  /// Whether no processor is present.
  @_semantics("tarwin.context.any")
  public var isEmpty: Bool {
    for index in 0..<64 {
      if words[index] != 0 { return false }
    }
    return true
  }

  /// Number of present processors. Counting is a fixed 64-word population
  /// operation and does not depend on machine or guest history.
  @_semantics("tarwin.context.any")
  public var count: Int {
    var result = 0
    for index in 0..<64 {
      result += words[index].nonzeroBitCount
    }
    return result
  }
}

/// Machine-wide VMID ownership for AArch64 stage-two translation.
///
/// A VMID names the lifetime of one guest translation namespace in every CPU
/// TLB that may have cached it. Reusing the number before all of those CPUs
/// have finished walking the old owner and executed the required current-VMID
/// invalidation would join two virtual machines' translation histories. The
/// allocator in this file is the architecture package's exact ownership half
/// of that rule.
///
/// VMID zero is allocatable. Unlike rv64's HFENCE.GVMA rs2 encoding, AArch64
/// stage-two operations do not carry a VMID operand at all, so zero has no
/// wildcard meaning here; `armStage2VMIDValid` also admits it architecturally.
/// Widths are exactly the machine's eight- or sixteen-bit evidence. The
/// bitmaps cover the architectural sixteen-bit VMID space in fixed storage.
/// Their scan bound depends only on the implemented width, never on guest
/// history. The value type deliberately does no locking: machine composition
/// stores it under the same serialization that owns guest creation,
/// publication and destruction.
public struct ArmVMIDAllocator: Sendable {
  /// Ownership state of one implementable VMID.
  public enum State: UInt8, Equatable, Sendable {
    /// Outside the machine's implemented width.
    case unavailable = 0
    /// Not owned by a translation namespace.
    case free = 1
    /// Owned by a live translation namespace.
    case allocated = 2
    /// Withdrawn from new use while its cross-CPU invalidation completes.
    case retiring = 3
  }

  private static let architecturalVMIDBits: UInt8 = 16

  /// Implemented VMID width, machine-wide: exactly eight or sixteen bits.
  public let vmidBits: UInt8

  private var allocated: InlineArray<1024, UInt64> = .init(repeating: 0)
  private var retiring: InlineArray<1024, UInt64> = .init(repeating: 0)

  /// Construct an allocator for a machine-wide VMID width. Reserved width
  /// evidence is refused rather than silently narrowed.
  @_semantics("tarwin.context.any")
  public init?(vmidBits: UInt8) {
    guard vmidBits == 8 || vmidBits == Self.architecturalVMIDBits else { return nil }
    self.vmidBits = vmidBits
  }

  /// Construct an allocator from validated machine-wide processor evidence.
  /// Nil means the machine failed the support closure or has no coherent
  /// architectural VMID width.
  @_semantics("tarwin.context.any")
  public init?(machine: ArmProcessorSetFeatures) {
    guard machine.supportsTarwin else { return nil }
    self.init(vmidBits: machine.minimumVMIDBits)
  }

  /// Number of VMIDs this machine can represent. Unlike rv64 this includes
  /// zero because the identifier has no wildcard operand meaning on AArch64.
  @_semantics("tarwin.context.any")
  public var capacity: UInt32 {
    UInt32(1) << UInt32(vmidBits)
  }

  private var implementedVMIDCount: Int { Int(capacity) }
  private var implementedWordCount: Int { (implementedVMIDCount + 63) / 64 }

  @_semantics("tarwin.context.any")
  private func bitmapLocation(_ vmid: UInt16) -> (word: Int, bit: UInt64)? {
    guard Int(vmid) < implementedVMIDCount else { return nil }
    return (Int(vmid) / 64, UInt64(1) << UInt64(vmid & 63))
  }

  /// The exact ownership state of one identifier. Identifiers above the
  /// machine's implemented width are `unavailable`, not free candidates.
  @_semantics("tarwin.context.any")
  public func state(of vmid: UInt16) -> State {
    guard let location = bitmapLocation(vmid) else { return .unavailable }
    if allocated[location.word] & location.bit != 0 { return .allocated }
    if retiring[location.word] & location.bit != 0 { return .retiring }
    return .free
  }

  /// Whether this allocator currently owns `vmid` for a live namespace.
  @_semantics("tarwin.context.any")
  public func owns(_ vmid: UInt16) -> Bool {
    state(of: vmid) == .allocated
  }

  @_semantics("tarwin.context.any")
  private func implementedMask(word: Int) -> UInt64 {
    let first = word * 64
    let remaining = implementedVMIDCount - first
    if remaining >= 64 { return UInt64.max }
    return (UInt64(1) << UInt64(remaining)) - 1
  }

  /// Allocate the lowest implementable free VMID. Lowest-first selection is
  /// deterministic and keeps narrow machines dense; it is not a security
  /// boundary. The scan is bounded by the architectural bitmap size and does
  /// no allocation. Nil means every implemented VMID is either live or
  /// awaiting retirement invalidation.
  @_semantics("tarwin.context.any")
  public mutating func allocate() -> UInt16? {
    var word = 0
    while word < implementedWordCount {
      let mask = implementedMask(word: word)
      let used = allocated[word] | retiring[word]
      let free = ~used & mask
      if free != 0 {
        let bit = free.trailingZeroBitCount
        let vmid = UInt16(word * 64 + bit)
        allocated[word] |= UInt64(1) << UInt64(bit)
        return vmid
      }
      word += 1
    }
    return nil
  }

  /// Move a live VMID into retirement and return the proof object the caller
  /// completes after invalidation. `cachedProcessors` is the composition's
  /// exact roster of dense logical CPUs that may hold the VMID: every CPU
  /// that ever published it since allocation, including CPUs whose publication
  /// has already been withdrawn but whose TLB entries have not yet been
  /// invalidated. The identifier is unavailable for new guests as soon as
  /// this succeeds.
  @_semantics("tarwin.context.any")
  public mutating func beginRetirement(
    of vmid: UInt16,
    cachedProcessors: ArmProcessorBitmap
  ) -> ArmVMIDRetirement? {
    guard let location = bitmapLocation(vmid),
      allocated[location.word] & location.bit != 0,
      retiring[location.word] & location.bit == 0
    else { return nil }
    allocated[location.word] &= ~location.bit
    retiring[location.word] |= location.bit
    return ArmVMIDRetirement(vmid: vmid, cachedProcessors: cachedProcessors)
  }

  /// Complete a retirement after the required cross-CPU invalidation. False
  /// means the token does not name a VMID still in retirement or still has a
  /// pending CPU invalidation, so no state is changed. A false result is
  /// ownership evidence that composition must not ignore: either the VMID was
  /// never retired, invalidation is incomplete or another completion already
  /// consumed the epoch.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func completeRetirement(
    _ retirement: ArmVMIDRetirement
  ) -> Bool {
    guard retirement.invalidationComplete,
      let location = bitmapLocation(retirement.vmid),
      retiring[location.word] & location.bit != 0,
      allocated[location.word] & location.bit == 0
    else { return false }
    retiring[location.word] &= ~location.bit
    return true
  }
}

/// Retirement evidence for one VMID epoch.
///
/// The token carries the exact dense-processor roster supplied when the epoch
/// was withdrawn and consumes one whole-context invalidation completion per
/// CPU. It is copyable value evidence, but copies cannot widen authority:
/// completing the allocator validates both that every required CPU completion
/// was recorded in the token being presented and that the live VMID is still
/// in retirement.
public struct ArmVMIDRetirement: Equatable, Sendable {
  /// VMID whose old translation namespace is being retired.
  public let vmid: UInt16
  /// Every dense logical CPU whose TLB may contain this epoch.
  public let cachedProcessors: ArmProcessorBitmap
  private var pendingProcessors: ArmProcessorBitmap

  @_semantics("tarwin.context.any")
  init(vmid: UInt16, cachedProcessors: ArmProcessorBitmap) {
    self.vmid = vmid
    self.cachedProcessors = cachedProcessors
    pendingProcessors = cachedProcessors
  }

  /// Whether `processor` still owes exact whole-context invalidation evidence.
  @_semantics("tarwin.context.any")
  public func isPending(_ processor: UInt64) -> Bool {
    pendingProcessors.contains(processor)
  }

  /// Number of CPUs whose invalidations have not yet been consumed.
  @_semantics("tarwin.context.any")
  public var pendingCount: Int { pendingProcessors.count }

  /// Whether every CPU in the retirement roster has supplied exact
  /// invalidation evidence. An empty roster is complete by construction: it
  /// is positive composition evidence that no CPU ever published this epoch.
  @_semantics("tarwin.context.any")
  public var invalidationComplete: Bool { pendingProcessors.isEmpty }

  /// The validated whole-context shootdown for this retirement. `context`
  /// must be the exact stage-two publication identity being retired; machine
  /// evidence decides only whether optional range instructions exist. The
  /// whole-context operation itself is mandatory architecture.
  @_semantics("tarwin.context.any")
  public func shootdown(
    context: ArmGuestTranslationContext,
    machine: ArmProcessorSetFeatures
  ) -> ArmGuestShootdown? {
    guard context.vmid == vmid else { return nil }
    return ArmGuestShootdown(.context, context: context, machine: machine)
  }

  /// Consume the outcome pinned in one remote shootdown record. The record
  /// binds the architectural result to the exact immutable shootdown the
  /// sender posted, so composition cannot accidentally pair a completion bit
  /// from one CPU or extent with the request of another. Pending,
  /// mismatched, failed or foreign completion retires nothing.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func recordCompletion(
    on processor: UInt64,
    record: borrowing ArmGuestShootdownRecord
  ) -> Bool {
    guard let outcome = record.outcome() else { return false }
    return recordCompletion(on: processor, outcome: outcome, shootdown: record.shootdown)
  }

  /// Consume one local or remote shootdown result. False means the processor
  /// was not still pending, the outcome is not completion, or the shootdown
  /// evidence is not the whole-context form for this VMID, so no retirement
  /// state changes.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func recordCompletion(
    on processor: UInt64,
    outcome: ArmGuestShootdownOutcome,
    shootdown: ArmGuestShootdown
  ) -> Bool {
    guard pendingProcessors.contains(processor),
      outcome.completed,
      shootdown.extent == .context,
      shootdown.context.vmid == vmid
    else { return false }
    return pendingProcessors.remove(processor)
  }
}
