/// Instruction-cache publication on x64 (Tarwin sections 7.2 and 8.3).
///
/// x64 instruction caches are coherent with data writes and with the other
/// logical processors of the machine, so Tarwin performs no cache clean or
/// invalidate on this architecture. The remaining architectural operation is
/// exact and small: after replacing bytes that the executing CPU may already
/// have speculatively fetched or decoded, that CPU executes a serializing
/// instruction before control reaches the replacement. CPUID is the
/// serializing primitive used here. Cross-processor publication still needs
/// the composing kernel's ordinary synchronization to make the store and the
/// instruction pointer update correctly ordered; this file does not invent a
/// remote cache operation the hardware does not have.

/// Which canonical half wholly contains an instruction range being
/// republished. Keeping the half explicit prevents a range from crossing the
/// non-canonical hole or the user/kernel boundary and then being treated as
/// one coherent publication.
public enum X64InstructionAddressSpace: UInt8, Equatable, Sendable {
  case user = 0
  case kernel = 1
}

/// A validated contiguous range of instruction bytes to execute after
/// replacement. Byte alignment is not required: x64 instructions are
/// variable-length and the architectural coherence rule applies to the
/// bytes, not to cache-line-aligned ownership. What is required is that the
/// whole half-open range stays inside one canonical address half without
/// wrapping the address space.
public struct X64InstructionPublication: Equatable, Sendable {
  public let address: UInt64
  public let count: UInt64
  public let space: X64InstructionAddressSpace
  public let la57: Bool

  /// The inclusive final byte. Kept as arithmetic evidence so consumers do
  /// not redo overflow-prone `address + count - 1` computation.
  public let lastByte: UInt64

  @_semantics("tarwin.context.any")
  public init?(address: UInt64, count: UInt64, la57: Bool) {
    guard count != 0 else { return nil }
    let (lastByte, overflow) = address.addingReportingOverflow(count - 1)
    guard !overflow else { return nil }

    let userLimit = x64KernelHalfBase(la57: la57) - 1
    if x64CanonicalUserAddress(address, la57: la57),
      x64CanonicalUserAddress(lastByte, la57: la57), lastByte <= userLimit
    {
      space = .user
    } else if x64CanonicalKernelAddress(address, la57: la57),
      x64CanonicalKernelAddress(lastByte, la57: la57)
    {
      space = .kernel
    } else {
      return nil
    }
    self.address = address
    self.count = count
    self.la57 = la57
    self.lastByte = lastByte
  }

  /// Whether this range ends before another valid publication in the same
  /// address ordering. Composition uses the predicate only for diagnostics
  /// and ordering checks; overlapping publications are otherwise independent
  /// stores and serializations.
  @_semantics("tarwin.context.any")
  public func precedes(_ other: X64InstructionPublication) -> Bool {
    space == other.space && lastByte < other.address
  }
}

/// The local CPU operation needed after instruction bytes are replaced.
/// Implementations are CPU-local and never allocation-owning.
public protocol X64InstructionCacheMachine {
  @_semantics("tarwin.context.any")
  mutating func serializeInstructionFetch()
}

/// Publish replacement instructions on the calling CPU. The store itself is
/// already coherent; this operation performs the one required serializing
/// instruction. Its input is an `X64InstructionPublication`, so canonical
/// range validation is type evidence rather than a runtime result. The
/// caller must have completed every data store in the range before
/// publication and must not treat this as permission, translation or
/// lifecycle evidence.
@_semantics("tarwin.context.any")
public func x64PublishInstructions<M: X64InstructionCacheMachine>(
  _ publication: X64InstructionPublication, machine: inout M
) {
  machine.serializeInstructionFetch()
}

/// Validate and publish one range in a single operation. False means no
/// serializing instruction was executed. This form is useful at a trampoline
/// or patching boundary where construction and publication are one atomic
/// caller decision; composition that patches several ranges should construct
/// each `X64InstructionPublication` first so malformed input cannot serialize
/// or partially publish earlier valid ranges unnoticed.
@_semantics("tarwin.context.any")
public func x64PublishInstructionRange<M: X64InstructionCacheMachine>(
  address: UInt64, count: UInt64, la57: Bool, machine: inout M
) -> Bool {
  guard let publication = X64InstructionPublication(
    address: address, count: count, la57: la57)
  else { return false }
  x64PublishInstructions(publication, machine: &machine)
  return true
}

/// Validate a batch whole before any publication. The caller receives false
/// when any element is malformed, so one bad range cannot cause earlier
/// ranges of the same logical patch to be serialized and entered while the
/// patch remains incomplete. Fixed output storage keeps the operation usable
/// in kernel composition without allocation.
///
/// `outputs` must contain at least `inputs.count` elements. Elements beyond
/// the input count are not inspected or written.
// Invariant: The count guard runs before indexing, so every output index
// written below is less than outputs.count. Inputs are indexed only up to
// their own count.
@_semantics("tarwin.context.any")
public func x64InstructionPublicationBatch(
  inputs: UnsafeBufferPointer<(address: UInt64, count: UInt64)>, la57: Bool,
  outputs: UnsafeMutableBufferPointer<X64InstructionPublication>
) -> Bool {
  guard inputs.count <= outputs.count else { return false }
  var index = 0
  while index < inputs.count {
    guard X64InstructionPublication(
      address: unsafe inputs[index].address, count: unsafe inputs[index].count, la57: la57) != nil
    else { return false }
    index += 1
  }
  index = 0
  while index < inputs.count {
    // The first pass proved construction succeeds for every element.
    guard let publication = X64InstructionPublication(
      address: unsafe inputs[index].address, count: unsafe inputs[index].count, la57: la57)
    else { return false }
    unsafe outputs[index] = publication
    index += 1
  }
  return true
}

/// Publish a validated batch after all of its replacement stores. Exactly
/// one serializing instruction is needed on the executing CPU, however many
/// contiguous or disjoint ranges the patch touched; publishing each range
/// separately would be correct but needlessly expensive. False means the
/// batch was empty and nothing was serialized.
// Invariant: The buffer is read only for its count and elements. Elements
// are immutable validated values, so no indexing arithmetic is needed here.
@_semantics("tarwin.context.any")
public func x64PublishInstructionBatch<M: X64InstructionCacheMachine>(
  publications: UnsafeBufferPointer<X64InstructionPublication>, machine: inout M
) -> Bool {
  guard publications.count != 0 else { return false }
  machine.serializeInstructionFetch()
  return true
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// The running CPU's serializing instruction-fetch boundary. CPUID leaf
  /// zero is always present once the x64 admission closure has run and is
  /// used for ordering only; its feature data is discarded. This type has no
  /// state and may be constructed at the exact patch boundary.
  public struct X64LocalInstructionCacheMachine: X64InstructionCacheMachine {
    @_semantics("tarwin.context.any")
    public init() {}

    // Invariant: `leaf` is four aligned UInt32 words living for the whole
    // closure. `x64ReadCPUID` validates the derived buffer before handing
    // its base to assembly, and only those four words are written.
    @_semantics("tarwin.context.any")
    public mutating func serializeInstructionFetch() {
      var leaf = InlineArray<4, UInt32>(repeating: 0)
      withUnsafeMutableBytes(of: &leaf) { raw in
        let words = unsafe raw.bindMemory(to: UInt32.self)
        _ = unsafe x64ReadCPUID(leaf: 0, subleaf: 0, into: words)
      }
    }
  }
#endif
