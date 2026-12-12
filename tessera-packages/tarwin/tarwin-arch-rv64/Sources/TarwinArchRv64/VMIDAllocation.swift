/// A fixed bitmap of Tarwin dense logical hart numbers.
///
/// The hypervisor uses this representation for retirement evidence because a
/// VMID's TLB lifetime is machine-wide even though every HFENCE.GVMA executes
/// on one hart. Storage and inspection are bounded by Tarwin's fixed logical
/// processor ceiling, never by the amount of guest history.
public struct Rv64HartBitmap: Equatable, Sendable {
  private var words: InlineArray<64, UInt64> = .init(repeating: 0)

  /// An empty hart population.
  @_semantics("tarwin.context.any")
  public init() {}

  /// The contiguous dense hart population `0..<count`, bounded by Tarwin's
  /// logical-processor ceiling. Sparse platform hart IDs are translated by
  /// boot composition before reaching this type.
  @_semantics("tarwin.context.any")
  public init?(contiguousHartCount count: UInt64) {
    guard count <= RvLogicalProcessor.limit else { return nil }
    var index: UInt64 = 0
    while index < count {
      _ = insert(index)
      index += 1
    }
  }

  @_semantics("tarwin.context.any")
  private func location(_ processor: UInt64) -> (word: Int, bit: UInt64)? {
    guard RvLogicalProcessor.valid(processor) else { return nil }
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

  /// Whether no hart is present.
  @_semantics("tarwin.context.any")
  public var isEmpty: Bool {
    for index in 0..<64 {
      if words[index] != 0 { return false }
    }
    return true
  }

  /// Number of present harts. Counting is a fixed 64-word population operation
  /// and does not depend on machine or guest history.
  @_semantics("tarwin.context.any")
  public var count: Int {
    var result = 0
    for index in 0..<64 {
      result += words[index].nonzeroBitCount
    }
    return result
  }
}

/// Machine-wide VMID ownership for rv64 G-stage translation.
///
/// A VMID is not merely a number dropped into `hgatp`. It names the lifetime
/// of one guest-physical translation namespace in every hart TLB that may
/// have cached it. Reusing the number before all of those harts have finished
/// walking the old owner and executed the required HFENCE.GVMA would join two
/// virtual machines' translation histories. The allocator in this file is
/// the architecture package's exact ownership half of that rule.
///
/// Tarwin never allocates VMID zero. Zero is architecturally valid in
/// `hgatp`, but the same value in HFENCE.GVMA's rs2 operand selects every
/// VMID rather than only a low-numbered guest. Reserving it removes that
/// ambiguity from retirement invalidation and leaves zero available to the
/// composition for Bare or explicitly untranslated execution.
///
/// The bitmaps cover the architectural fourteen-bit VMID space in fixed
/// storage. Their scan bound depends only on the implemented VMID width, never
/// on the number of virtual machines created or retired in the past. The value
/// type deliberately does no locking: machine composition stores it under the
/// same serialization that owns guest creation, publication and destruction.
public struct Rv64VMIDAllocator: Sendable {
  /// Ownership state of one implementable nonzero VMID.
  public enum State: UInt8, Equatable, Sendable {
    /// Outside the hart's implemented width, or the Tarwin-reserved zero VMID.
    case unavailable = 0
    /// Not owned by a translation namespace.
    case free = 1
    /// Owned by a live translation namespace.
    case allocated = 2
    /// Withdrawn from new use while its cross-hart invalidation completes.
    case retiring = 3
  }

  private static let architecturalVMIDBits: UInt8 = 14

  /// Implemented low bits of the architectural VMID field, machine-wide.
  public let vmidBits: UInt8

  private var allocated: InlineArray<256, UInt64> = .init(repeating: 0)
  private var retiring: InlineArray<256, UInt64> = .init(repeating: 0)

  /// Construct an allocator for a machine with at least one nonzero VMID.
  /// A machine whose WARL evidence implements only VMID zero cannot support
  /// a Tarwin guest under this port's unambiguous retirement rule, so it is
  /// refused rather than given an allocator that can never allocate.
  @_semantics("tarwin.context.any")
  public init?(vmidBits: UInt8) {
    guard vmidBits > 0, vmidBits <= Self.architecturalVMIDBits else { return nil }
    self.vmidBits = vmidBits
  }

  /// Construct an allocator from the machine's validated hypervisor
  /// execution capabilities.
  @_semantics("tarwin.context.any")
  public init?(capabilities: Rv64HypervisorExecutionCapabilities) {
    self.init(vmidBits: capabilities.vmidBits)
  }

  /// Number of nonzero VMIDs this machine can own at once.
  @_semantics("tarwin.context.any")
  public var capacity: UInt16 {
    UInt16((UInt32(1) << UInt32(vmidBits)) - 1)
  }

  private var implementedVMIDCount: Int { Int(capacity) + 1 }
  private var implementedWordCount: Int { (implementedVMIDCount + 63) / 64 }

  @_semantics("tarwin.context.any")
  private func bitmapLocation(_ vmid: UInt16) -> (word: Int, bit: UInt64)? {
    guard vmid != 0, Int(vmid) < implementedVMIDCount else { return nil }
    return (Int(vmid) / 64, UInt64(1) << UInt64(vmid & 63))
  }

  /// The exact ownership state of one identifier. Zero and identifiers above
  /// the machine's implemented width are `unavailable`, not free candidates.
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

  /// Allocate the lowest implementable nonzero free VMID. Lowest-first
  /// selection is deterministic and keeps narrow machines dense; it is not a
  /// security boundary. The scan is bounded by the architectural bitmap size
  /// and does no allocation. Nil means every implemented nonzero VMID is
  /// either live or awaiting retirement invalidation.
  @_semantics("tarwin.context.any")
  public mutating func allocate() -> UInt16? {
    var word = 0
    while word < implementedWordCount {
      var mask = implementedMask(word: word)
      if word == 0 { mask &= ~UInt64(1) }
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
  /// completes after invalidation. `cachedHarts` is the composition's exact
  /// roster of dense logical harts that may hold the VMID: every hart that
  /// ever published it since allocation, including harts whose publication
  /// has already been withdrawn but whose TLB entries have not yet been
  /// fenced. The identifier is unavailable for new guests as soon as this
  /// succeeds.
  @_semantics("tarwin.context.any")
  public mutating func beginRetirement(
    of vmid: UInt16,
    cachedHarts: Rv64HartBitmap
  ) -> Rv64VMIDRetirement? {
    guard let location = bitmapLocation(vmid),
      allocated[location.word] & location.bit != 0,
      retiring[location.word] & location.bit == 0
    else { return nil }
    allocated[location.word] &= ~location.bit
    retiring[location.word] |= location.bit
    return Rv64VMIDRetirement(vmid: vmid, cachedHarts: cachedHarts)
  }

  /// Complete a retirement after the required cross-hart invalidation. False
  /// means the token does not name a VMID still in retirement or still has a
  /// pending hart fence, so no state is changed. A false result is ownership
  /// evidence that composition must not ignore: either the VMID was never
  /// retired, invalidation is incomplete or another completion already
  /// consumed the epoch.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func completeRetirement(
    _ retirement: Rv64VMIDRetirement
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
/// The token carries the exact dense-hart roster supplied when the epoch was
/// withdrawn and consumes one whole-VMID fence completion per hart. It is
/// copyable value evidence, but copies cannot widen authority: completing the
/// allocator validates both that every required hart fence was recorded in
/// the token being presented and that the live VMID is still in retirement.
public struct Rv64VMIDRetirement: Equatable, Sendable {
  /// VMID whose old translation namespace is being retired.
  public let vmid: UInt16
  /// Every dense logical hart whose TLB may contain this epoch.
  public let cachedHarts: Rv64HartBitmap
  private var pendingHarts: Rv64HartBitmap

  @_semantics("tarwin.context.any")
  init(vmid: UInt16, cachedHarts: Rv64HartBitmap) {
    self.vmid = vmid
    self.cachedHarts = cachedHarts
    pendingHarts = cachedHarts
  }

  /// Whether `processor` still owes exact whole-VMID fence evidence.
  @_semantics("tarwin.context.any")
  public func isPending(_ processor: UInt64) -> Bool {
    pendingHarts.contains(processor)
  }

  /// Number of harts whose fences have not yet been consumed.
  @_semantics("tarwin.context.any")
  public var pendingCount: Int { pendingHarts.count }

  /// Whether every hart in the retirement roster has supplied exact fence
  /// evidence. An empty roster is complete by construction: it is positive
  /// composition evidence that no hart ever published this epoch.
  @_semantics("tarwin.context.any")
  public var invalidationComplete: Bool { pendingHarts.isEmpty }

  /// Consume one local or remote shootdown result. False means the processor
  /// was not still pending or the evidence is not the whole-address-space
  /// HFENCE.GVMA result for this VMID, so no retirement state changes.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func recordFenceCompletion(
    on processor: UInt64,
    evidence: Rv64GuestLocalInvalidation
  ) -> Bool {
    guard pendingHarts.contains(processor),
      evidence.wholeGuestAddressSpace,
      evidence.rs1 == 0,
      evidence.rs2 == UInt64(vmid)
    else { return false }
    return pendingHarts.remove(processor)
  }

  /// Consume the completed outcome of one pinned remote or local shootdown
  /// record. This is stronger evidence than a detached operand triple: the
  /// record has already compared its published HFENCE.GVMA operands with the
  /// immutable validated shootdown the sender posted. Pending, failed,
  /// malformed or foreign completion retires nothing.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func recordFenceCompletion(
    on processor: UInt64,
    record: borrowing Rv64GuestShootdownRecord
  ) -> Bool {
    guard let outcome = record.outcome(),
      case .completed(let evidence) = outcome
    else { return false }
    return recordFenceCompletion(on: processor, evidence: evidence)
  }

  /// HFENCE.GVMA operands that invalidate every guest-physical translation
  /// cached for this VMID on one hart. These operands must be executed on
  /// every hart in `cachedHarts` and their resulting evidence consumed by
  /// `recordFenceCompletion` before the allocator can complete retirement.
  @_semantics("tarwin.context.any")
  public var allGuestAddressOperands: (rs1: UInt64, rs2: UInt64) {
    (0, UInt64(vmid))
  }

  /// The validated whole-address-space shootdown for this retirement in one
  /// VM x4 mode. Composition posts or executes the result on every hart in
  /// `cachedHarts`; the resulting local evidence is the input to
  /// `recordFenceCompletion`.
  @_semantics("tarwin.context.any")
  public func shootdown(mode: Rv64GuestTranslationMode) -> Rv64GuestShootdown? {
    Rv64GuestShootdown(.guestAddressSpace(vmid: vmid), mode: mode)
  }
}
