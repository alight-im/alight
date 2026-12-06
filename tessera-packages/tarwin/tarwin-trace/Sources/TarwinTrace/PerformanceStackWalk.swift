// §28.3 call-chain evidence. The sample writer deliberately receives
// iterators rather than raw stack memory; these walkers are the canonical
// bounded interpretation of the two chain representations those iterators
// expose. They perform no allocation and no memory access themselves: the
// architecture composition supplies a nonfaulting word reader for the exact
// interrupted context, while this file owns alignment, range, monotonicity,
// arithmetic overflow and chain-termination validation.

/// Whether the caller frame of a frame-pointer chain lies at higher or lower
/// addresses than the frame that called it. Mainline aarch64, x64 and rv64
/// frames all chain towards higher addresses because their ordinary stacks
/// grow downwards, but the direction is explicit so an unconventional runtime
/// cannot be silently misread.
public enum PerformanceCallerDirection: UInt8, Sendable {
  case higher = 1
  case lower = 2
}

/// One validated half-open memory range `[base, end)` that chain walking may
/// read. The range is evidence supplied by the interrupted context's owner;
/// it is not inferred from the chain bytes themselves.
public struct PerformanceMemoryRange: Equatable, Sendable {
  public let base: UInt64
  public let end: UInt64

  /// A chain-readable range must hold at least one 64-bit word and must not
  /// wrap the address space.
  public init?(base: UInt64, end: UInt64) {
    guard end > base, end - base >= 8 else { return nil }
    self.base = base
    self.end = end
  }

  /// Number of bytes in the half-open range.
  public var count: UInt64 { end - base }

  /// True when a read of `bytes` starting at `address` lies wholly inside
  /// the range. Arithmetic is ordered so a large `address` or byte count
  /// cannot wrap into acceptance.
  public func contains(_ address: UInt64, bytes: UInt64) -> Bool {
    guard bytes != 0, bytes <= count, address >= base else { return false }
    return address <= end - bytes
  }
}

/// The byte layout of one linked frame record. Offsets are signed because
/// rv64's conventional frame pointer names the end of the fixed frame record
/// rather than its first byte. `linkOffset` reads the caller frame pointer
/// and `returnAddressOffset` reads the return PC; both name complete 64-bit
/// words in the same validated stack range.
public struct PerformanceFrameLayout: Equatable, Sendable {
  public let linkOffset: Int64
  public let returnAddressOffset: Int64
  public let alignment: UInt64
  public let callerDirection: PerformanceCallerDirection

  private init(
    uncheckedLinkOffset: Int64, returnAddressOffset: Int64, alignment: UInt64,
    callerDirection: PerformanceCallerDirection
  ) {
    self.linkOffset = uncheckedLinkOffset
    self.returnAddressOffset = returnAddressOffset
    self.alignment = alignment
    self.callerDirection = callerDirection
  }

  /// A frame layout is valid only when every frame address it accepts can
  /// be checked exactly: the alignment is a nonzero power of two no larger
  /// than a page, and both word offsets are eight-byte aligned and close to
  /// the frame pointer. The offset bound is not a chain limit; it rejects
  /// layouts whose signed arithmetic could leave the concept of a frame
  /// record and become an indirect memory scan.
  public init?(
    linkOffset: Int64, returnAddressOffset: Int64, alignment: UInt64,
    callerDirection: PerformanceCallerDirection
  ) {
    guard alignment != 0, alignment <= 4096, alignment & (alignment - 1) == 0,
      linkOffset >= -4096, linkOffset <= 4096, linkOffset % 8 == 0,
      returnAddressOffset >= -4096, returnAddressOffset <= 4096,
      returnAddressOffset % 8 == 0, linkOffset != returnAddressOffset
    else { return nil }
    self.init(
      uncheckedLinkOffset: linkOffset, returnAddressOffset: returnAddressOffset,
      alignment: alignment, callerDirection: callerDirection)
  }

  /// aarch64's frame record: `x29` names the saved prior frame pointer at
  /// `[fp]` and the link register at `[fp + 8]`. The ABI keeps frame records
  /// 16-byte aligned.
  public static let aarch64 = PerformanceFrameLayout(
    uncheckedLinkOffset: 0, returnAddressOffset: 8, alignment: 16,
    callerDirection: .higher)

  /// x64's frame record: `rbp` names the saved prior frame pointer at
  /// `[rbp]` and the return RIP at `[rbp + 8]`. A frame established by the
  /// System V prologue is 16-byte aligned.
  public static let x64 = PerformanceFrameLayout(
    uncheckedLinkOffset: 0, returnAddressOffset: 8, alignment: 16,
    callerDirection: .higher)

  /// rv64's conventional frame record: `s0/fp` is the caller's stack pointer
  /// after the fixed prologue allocation, with the prior frame pointer at
  /// `[fp - 16]` and return address at `[fp - 8]`. Frames are 16-byte
  /// aligned.
  public static let rv64 = PerformanceFrameLayout(
    uncheckedLinkOffset: -16, returnAddressOffset: -8, alignment: 16,
    callerDirection: .higher)
}

/// The result of interpreting one frame-pointer link.
public enum PerformanceFrameStep: Equatable, Sendable {
  /// A zero frame pointer is the caller-established end of the chain.
  case end
  /// The frame or its link violates the supplied range, alignment, read or
  /// monotonicity contract. Sampling treats this as truncation; it must not
  /// become a discontinuous scan through attacker-controlled memory.
  case invalid
  /// One valid frame. `next` may be zero, in which case `pc` is still the
  /// return PC of the outermost frame and the following step is `.end`.
  case frame(next: UInt64, pc: UInt64)
}

@inline(__always)
func performanceAddSignedOffset(_ base: UInt64, _ offset: Int64) -> UInt64? {
  if offset >= 0 {
    let amount = UInt64(offset)
    guard base <= UInt64.max - amount else { return nil }
    return base + amount
  }
  // Layout validation keeps offsets above -4097, so negation cannot overflow.
  let amount = UInt64(-offset)
  guard base >= amount else { return nil }
  return base - amount
}

/// Bounded validator and iterator for one architecture's linked frame chain.
/// It is copyable evidence configuration, not an owner of stack memory.
public struct PerformanceFrameWalker: Equatable, Sendable {
  public let layout: PerformanceFrameLayout
  public let memory: PerformanceMemoryRange

  /// Bind one exact frame layout to the interrupted context's exact stack
  /// range. The stack owner must already have established that the range is
  /// valid memory for the duration of the interrupt pass.
  public init(layout: PerformanceFrameLayout, memory: PerformanceMemoryRange) {
    self.layout = layout
    self.memory = memory
  }

  /// Interpret the frame record `frame`. The `readWord` callback must be
  /// nonfaulting and must return nil for memory unavailable to the
  /// interrupted context; this walker additionally requires the two record
  /// words to lie inside `memory`, the frame pointer to carry the layout's
  /// alignment, a nonzero return PC and a strictly monotonic nonzero caller
  /// link. Strict monotonicity is what makes a corrupted cycle terminate in
  /// bounded iteration rather than relying on the sample format's outer cap.
  public func step(
    _ frame: UInt64, readWord: (UInt64) -> UInt64?
  ) -> PerformanceFrameStep {
    guard frame != 0 else { return .end }
    guard frame % layout.alignment == 0,
      let linkAddress = performanceAddSignedOffset(frame, layout.linkOffset),
      let returnAddress = performanceAddSignedOffset(frame, layout.returnAddressOffset),
      linkAddress != returnAddress,
      memory.contains(linkAddress, bytes: 8),
      memory.contains(returnAddress, bytes: 8),
      let next = readWord(linkAddress),
      let pc = readWord(returnAddress), pc != 0
    else { return .invalid }
    if next != 0 {
      switch layout.callerDirection {
      case .higher:
        guard next > frame else { return .invalid }
      case .lower:
        guard next < frame else { return .invalid }
      }
    }
    return .frame(next: next, pc: pc)
  }

  /// The closure shape `writePerformanceSample` consumes. `.end` and
  /// `.invalid` both end the recorded chain; the distinction remains
  /// available through `step` to interrupt diagnostics, while serialization
  /// must not write partial malformed links as though they were evidence.
  public func sampleStep(
    _ frame: UInt64, readWord: (UInt64) -> UInt64?
  ) -> (next: UInt64, pc: UInt64)? {
    switch step(frame, readWord: readWord) {
    case .frame(let next, let pc): return (next: next, pc: pc)
    case .end, .invalid: return nil
    }
  }
}

/// A hardware or software return-address stack in Tarwin's canonical shadow
/// topology: eight-byte return PCs, index zero at `newestPointer`, and older
/// entries at successively higher addresses. This is the topology of the
/// kernel's shadow-stack model and of the downward-growing supervisor shadow
/// stacks the architectures expose to profiling. Restore-token or other
/// architecture-specific entries must be filtered by the composition's word
/// reader rather than reinterpreted here as PCs.
public struct PerformanceReturnStack: Equatable, Sendable {
  public let memory: PerformanceMemoryRange
  public let newestPointer: UInt64
  public let alignment: UInt64

  /// Bind the newest-entry pointer to its exact memory range. `newestPointer`
  /// may equal `memory.end`, the empty-stack position; reading index zero
  /// then fails range validation and cleanly ends iteration. The alignment
  /// must be a power of two at least eight bytes wide.
  public init?(memory: PerformanceMemoryRange, newestPointer: UInt64, alignment: UInt64 = 8) {
    guard alignment >= 8, alignment <= 4096, alignment & (alignment - 1) == 0,
      newestPointer % alignment == 0,
      newestPointer >= memory.base, newestPointer <= memory.end
    else { return nil }
    self.memory = memory
    self.newestPointer = newestPointer
    self.alignment = alignment
  }

  /// The return PC `index` entries older than the newest, or nil at the end
  /// of valid evidence. Iteration is explicitly capped at the sample format's
  /// chain capacity even when the hardware stack is deeper, so multiplication
  /// cannot overflow and one interrupt never walks unbounded history. A
  /// nonzero PC outside the range, an unaligned entry or an unavailable word
  /// ends the chain rather than skipping forward through untrusted bytes.
  public func pc(at index: UInt64, readWord: (UInt64) -> UInt64?) -> UInt64? {
    guard index < PerformanceSampleLayout.callersPerChain else { return nil }
    let byteOffset = index * 8
    guard newestPointer <= UInt64.max - byteOffset else { return nil }
    let address = newestPointer + byteOffset
    guard memory.contains(address, bytes: 8), let pc = readWord(address), pc != 0 else {
      return nil
    }
    return pc
  }
}
