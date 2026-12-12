/// Data-cache line maintenance on x64 (Tarwin sections 13, 20 and 26).
///
/// Ordinary coherent DMA never uses these instructions on x64. They exist
/// for memory whose durability or placement contract is stronger than cache
/// residency: persistent-memory writeback, a device or file-system boundary
/// that must know when dirty bytes have left the CPU cache, and cache-line
/// demotion where policy can prove the line will not be needed again soon.
/// The port keeps those meanings distinct. A writeback request may use CLWB
/// or either invalidating flush form because all three write a dirty line
/// back; a writeback-and-invalidate request may never substitute CLWB
/// because CLWB does not guarantee invalidation; demotion has no substitute.
///
/// The architectural operations are line operations over linear addresses.
/// Translation, permissions, persistence-domain knowledge and object lifetime
/// remain composition proofs. This surface supplies exact CPUID evidence,
/// canonical range validation and ordering discipline, never permission to
/// access the address.

/// CPUID evidence for x64 cache-line maintenance. CLFLUSH itself is the
/// baseline line operation and supplies the line size in CPUID.1:EBX[15:8]
/// as a count of eight-byte units. CLFLUSHOPT and CLWB are CPUID.7.0:EBX
/// features; CLDEMOTE is CPUID.7.0:ECX[25]. The evidence value exists only
/// when the baseline CLFLUSH encoding and a nonzero line size are present.
public struct X64CacheMaintenanceFeatures: Equatable, Sendable {
  /// Bytes in one cache line for the maintenance instructions, decoded from
  /// architectural evidence rather than assumed to be the common 64 bytes.
  public let lineBytes: UInt16
  public let clflushopt: Bool
  public let clwb: Bool
  public let cldemote: Bool

  /// Decode one CPU's paired leaf-1 and leaf-7 evidence. `nil` means the
  /// CPU has no exact cache-maintenance line primitive under this contract;
  /// composition must not fall back to a guessed line width.
  @_semantics("tarwin.context.any")
  public init?(cpuid1EBX: UInt64, cpuid1EDX: UInt64, cpuid7EBX: UInt64, cpuid7ECX: UInt64) {
    guard cpuid1EDX & (UInt64(1) << 19) != 0 else { return nil }
    let units = (cpuid1EBX >> 8) & 0xff
    guard units != 0 else { return nil }
    lineBytes = UInt16(units * 8)
    clflushopt = cpuid7EBX & (UInt64(1) << 23) != 0
    clwb = cpuid7EBX & (UInt64(1) << 24) != 0
    cldemote = cpuid7ECX & (UInt64(1) << 25) != 0
  }

  /// Machine-wide evidence for two CPUs. Instruction availability survives
  /// only when both CPUs have it. The smaller reported line width remains a
  /// correct common probe interval: extra operations on a wider-line CPU are
  /// redundant but never skip one of that CPU's lines, while using the wider
  /// width on a narrower-line CPU could skip lines entirely.
  @_semantics("tarwin.context.any")
  public func intersected(with other: Self) -> Self {
    Self(
      lineBytes: min(lineBytes, other.lineBytes),
      clflushopt: clflushopt && other.clflushopt,
      clwb: clwb && other.clwb,
      cldemote: cldemote && other.cldemote)
  }

  @_semantics("tarwin.context.any")
  private init(lineBytes: UInt16, clflushopt: Bool, clwb: Bool, cldemote: Bool) {
    self.lineBytes = lineBytes
    self.clflushopt = clflushopt
    self.clwb = clwb
    self.cldemote = cldemote
  }
}

/// What the composing memory owner needs one cache-line pass to mean.
public enum X64CacheMaintenanceIntent: UInt8, Equatable, Sendable {
  /// Dirty data reaches the memory backing the line. The line may remain
  /// cached afterward when the best available instruction is CLWB.
  case writeBack = 0
  /// Dirty data reaches memory and the line is no longer valid in cache.
  case writeBackAndInvalidate = 1
  /// Move the line toward a more distant cache level without claiming a
  /// durable writeback or invalidation result.
  case demote = 2
}

/// The exact instruction selected for one maintenance pass. Keeping the
/// selection explicit makes host and machine evidence agree about whether
/// invalidation was guaranteed and whether a completion fence is required.
public enum X64CacheMaintenanceInstruction: UInt8, Equatable, Sendable {
  case clflush = 0
  case clflushopt = 1
  case clwb = 2
  case cldemote = 3

  /// Whether this instruction is weakly ordered enough that the architecture
  /// contract requires SFENCE before later durability evidence may be
  /// published. CLFLUSH is architecturally ordered; the optimized forms are
  /// weakly ordered and use SFENCE as their completion boundary.
  @_semantics("tarwin.context.any")
  public var requiresCompletionFence: Bool {
    self != .clflush
  }
}

/// Select the strongest exact instruction for `intent`, or nil when the CPU
/// evidence has no instruction with that meaning. Cheaper optimized forms are
/// preferred only when they preserve the requested result.
@_semantics("tarwin.context.any")
public func x64CacheMaintenanceInstruction(
  for intent: X64CacheMaintenanceIntent,
  features: X64CacheMaintenanceFeatures
) -> X64CacheMaintenanceInstruction? {
  switch intent {
  case .writeBack:
    if features.clwb { return .clwb }
    if features.clflushopt { return .clflushopt }
    return .clflush
  case .writeBackAndInvalidate:
    return features.clflushopt ? .clflushopt : .clflush
  case .demote:
    return features.cldemote ? .cldemote : nil
  }
}

/// Which canonical half wholly contains a cache-maintenance byte range. This
/// mirrors instruction publication: a range crossing the non-canonical hole
/// or the user/kernel boundary is not one coherent architecture operation.
public enum X64CacheMaintenanceAddressSpace: UInt8, Equatable, Sendable {
  case user = 0
  case kernel = 1
}

/// A validated nonempty linear byte range decomposed into the exact cache
/// lines it touches. Cache instructions may name any byte in a line, so the
/// first probe is the range's first byte rather than an address rounded down
/// into memory the owner may not have proved mapped. Later probes advance by
/// the reported line width and the final probe is clamped to the last byte;
/// every probe therefore stays inside the validated byte range while still
/// touching every intersected architectural line.
public struct X64CacheMaintenanceRange: Equatable, Sendable {
  public let address: UInt64
  public let count: UInt64
  public let lastByte: UInt64
  public let space: X64CacheMaintenanceAddressSpace
  public let la57: Bool
  public let lineBytes: UInt16
  public let lineCount: UInt64

  /// Validate the range whole before any cache instruction executes. The
  /// input must be nonempty, not wrap, and remain wholly inside one canonical
  /// half for the paging width. This is not translation or permission
  /// evidence; it is the exact architectural range discipline.
  @_semantics("tarwin.context.any")
  public init?(
    address: UInt64, count: UInt64, la57: Bool,
    features: X64CacheMaintenanceFeatures
  ) {
    guard count != 0 else { return nil }
    let (lastByte, overflow) = address.addingReportingOverflow(count - 1)
    guard !overflow else { return nil }

    if x64CanonicalUserAddress(address, la57: la57),
      x64CanonicalUserAddress(lastByte, la57: la57)
    {
      space = .user
    } else if x64CanonicalKernelAddress(address, la57: la57),
      x64CanonicalKernelAddress(lastByte, la57: la57)
    {
      space = .kernel
    } else {
      return nil
    }

    let width = UInt64(features.lineBytes)
    let firstLine = address - address % width
    let lastLine = lastByte - lastByte % width
    self.address = address
    self.count = count
    self.lastByte = lastByte
    self.la57 = la57
    lineBytes = features.lineBytes
    lineCount = (lastLine - firstLine) / width + 1
  }

  /// The linear probe address for line `index`, or nil outside the validated
  /// line count. The first probe is inside the first line and every later
  /// probe is inside its corresponding line; when arithmetic would step past
  /// the end because the first probe was unaligned, the last byte is still
  /// inside that final line and inside memory the caller proved valid.
  @_semantics("tarwin.context.any")
  public func probeAddress(index: UInt64) -> UInt64? {
    guard index < lineCount else { return nil }
    if index == 0 { return address }
    let (offset, overflow) = index.multipliedReportingOverflow(by: UInt64(lineBytes))
    guard !overflow else { return nil }
    let (probe, probeOverflow) = address.addingReportingOverflow(offset)
    guard !probeOverflow else { return nil }
    return min(probe, lastByte)
  }
}

/// CPU-local execution hooks for a cache-maintenance pass. Implementations
/// are owned by the executing CPU and perform no allocation. The instruction
/// selection is input evidence: a machine must not substitute a different
/// operation silently.
public protocol X64CacheMaintenanceMachine {
  @_semantics("tarwin.context.any")
  mutating func maintainCacheLine(
    address: UInt64, instruction: X64CacheMaintenanceInstruction)

  /// Execute the store fence that completes weakly ordered optimized cache
  /// maintenance. This is not invoked after CLFLUSH because CLFLUSH is already
  /// architecturally ordered.
  @_semantics("tarwin.context.any")
  mutating func fenceCacheMaintenance()
}

/// Execute one validated maintenance pass. False means no cache instruction
/// or fence executed because the feature evidence has no instruction with the
/// requested meaning. When an optimized weakly ordered instruction is used,
/// SFENCE is issued exactly once after every line operation and before the
/// caller may publish durability or cache-placement completion.
// Invariant: `range.probeAddress` is called only with `index < lineCount`,
// the same condition under which it is total. No machine hook runs until
// instruction selection has succeeded.
@_semantics("tarwin.context.any")
public func x64ExecuteCacheMaintenance<M: X64CacheMaintenanceMachine>(
  range: X64CacheMaintenanceRange,
  intent: X64CacheMaintenanceIntent,
  features: X64CacheMaintenanceFeatures,
  machine: inout M
) -> Bool {
  guard range.lineBytes == features.lineBytes,
    let instruction = x64CacheMaintenanceInstruction(for: intent, features: features)
  else { return false }

  var index: UInt64 = 0
  while index < range.lineCount {
    guard let probe = range.probeAddress(index: index) else { return false }
    machine.maintainCacheLine(address: probe, instruction: instruction)
    index += 1
  }
  if instruction.requiresCompletionFence {
    machine.fenceCacheMaintenance()
  }
  return true
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_cache_clflush") private func cacheCLFlush(_ address: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_cache_clflushopt") private func cacheCLFlushOpt(_ address: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_cache_clwb") private func cacheCLWB(_ address: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_cache_cldemote") private func cacheCLDemote(_ address: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_cache_sfence") private func cacheSFence()
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_cache_wbinvd") private func cacheWBINVD()

  /// Execute WBINVD on the calling logical processor. This is exact machine
  /// maintenance, not line maintenance: every dirty line associated with the
  /// processor is written back and invalidated. It exists for destructive
  /// architecture transitions such as TDX KeyID conversion and cache-control
  /// reprogramming. The caller owns serialization, interruptibility and the
  /// proof that no dirty data may remain in any other processor's cache;
  /// executing this on one CPU never claims a machine-wide transition by
  /// itself.
  // Invariant: the assembly entry is exactly WBINVD. It names no memory
  // operand, returns no value and touches only architectural cache state.
  @_semantics("tarwin.context.any")
  public func x64WriteBackInvalidateLocalCaches() {
    cacheWBINVD()
  }

  /// The executing CPU's cache-maintenance machine. It carries no state;
  /// translation, ownership and serialization are the caller's composition.
  public struct X64LocalCacheMaintenanceMachine: X64CacheMaintenanceMachine {
    @_semantics("tarwin.context.any")
    public init() {}

    // Invariant: `address` came from a validated range and the caller owns
    // its translation. Each assembly entry performs exactly one architectural
    // line operation at that linear address and touches no other state.
    @_semantics("tarwin.context.any")
    public mutating func maintainCacheLine(
      address: UInt64, instruction: X64CacheMaintenanceInstruction
    ) {
      switch instruction {
      case .clflush: cacheCLFlush(address)
      case .clflushopt: cacheCLFlushOpt(address)
      case .clwb: cacheCLWB(address)
      case .cldemote: cacheCLDemote(address)
      }
    }

    // Invariant: the assembly entry is exactly SFENCE; it neither reads nor
    // writes cache-line state and needs no owned memory operand.
    @_semantics("tarwin.context.any")
    public mutating func fenceCacheMaintenance() {
      cacheSFence()
    }
  }
#endif
