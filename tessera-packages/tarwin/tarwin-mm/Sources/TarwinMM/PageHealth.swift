/// The memory-health decision for one physical page.
///
/// Dispositions are consumed under the allocator/reverse-map lock.
/// Retirement prevents reuse, not access through an existing mapping.
public enum PageErrorAction: Equatable {
  /// The reporting inventory does not manage this physical page.
  case notManaged
  /// A corrected report was counted below the retirement threshold.
  case counted
  /// The page crossed retirement policy while free, so no backing had to move.
  case retiredFree
  /// The occupied page must be evacuated before physical retirement.
  case evacuate
  /// A corrected report arrived after uncorrectable poisoning; copying is forbidden.
  case alreadyPoisoned
  /// An uncorrectable error affects memory owned only by user mappings.
  case terminateUserMappings
  /// An uncorrectable error affects kernel, mixed or unknown memory.
  case kernelPanic
}

/// Ownership classification of one physical page for fatal memory-error policy.
public enum FrameUse {
  /// Every authoritative owner is user-visible object backing.
  case userMappingsOnly
  /// Kernel memory, device memory, unknown memory or inconsistent ownership.
  case kernelOrUnknown
}

/// Correctable-error accounting for one 64-page buddy leaf.
///
/// The state is deliberately separate from `PageArena`: allocation hot paths
/// copy and inspect the small arena record, while memory-error accounting is
/// cold and must scale to every leaf without making those copies large. The
/// buddy set indexes one state by the same exact physical-address lookup it
/// uses for free, so a report costs the hash-chain probes of its leaf and
/// never a scan of machine memory. Both fields are initialized to zero by
/// `installMemoryErrorStates`; the storage itself is caller-pinned for the
/// life of the kernel, as every other fixed memory-management table is.
public struct MemoryErrorLeafState {
  /// Saturating corrected-report count of each page in the leaf.
  var corrected = InlineArray<64, UInt32>(repeating: 0)
  /// Pages an uncorrectable report has poisoned. A correctable report after
  /// this bit is never allowed to become a data-copying evacuation.
  var poisoned: UInt64 = 0

  public init() {}
}

/// Own one physical leaf and its 64 private, initialized counter slots for
/// the lifetime of that RAM. The caller serializes reports, mapping changes
/// and allocation. Do not reconstruct an arena over retired pages.
public struct MonitoredPageArena: ~Copyable {
  private var arena: PageArena
  private let counts: RecordTable<UInt32>
  private let threshold: UInt32
  private var poisoned: UInt64 = 0
  public var base: UInt64 { arena.base }
  public var pageSize: UInt64 { arena.pageSize }
  var hasAllocations: Bool { arena.occupied != 0 }
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  func hasSeparateCounters(from bytes: UnsafeMutableRawBufferPointer) -> Bool {
    let a = unsafe UInt(bitPattern: counts.baseAddress), b = UInt(bitPattern: bytes.baseAddress)
    return a <= b ? UInt(counts.count * MemoryLayout<UInt32>.stride) <= b - a : UInt(bytes.count) <= a - b
  }

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init?(fresh arena: consuming PageArena, counts: UnsafeMutableBufferPointer<UInt32>,
    threshold: UInt32) {
    guard arena.usable != 0, arena.occupied == 0, arena.retired == 0,
      counts.count == 64, threshold < .max else { return nil }
    for i in counts.indices { unsafe counts[i] = 0 }
    self.arena = consume arena
    self.counts = unsafe RecordTable(counts)
    self.threshold = threshold
  }

  public mutating func take(order: UInt8) -> Allocation { takePages(&arena, order: order) }

  /// Only after every CPU/device mapping of the allocation has been revoked
  /// and drained. Freeing an enclosing block never un-retires a page in it.
  public mutating func give(address: UInt64, order: UInt8) -> Bool {
    givePages(&arena, address: address, order: order)
  }

  private func index(_ physical: UInt64) -> Int? {
    guard physical >= arena.base else { return nil }
    let i = (physical - arena.base) / arena.pageSize
    guard i < 64, arena.usable & (1 << i) != 0 else { return nil }
    return Int(i)
  }

  public func correctedCount(at physical: UInt64) -> UInt32? {
    guard let i = index(physical) else { return nil }
    return counts[i]
  }

  public mutating func corrected(at physical: UInt64) -> PageErrorAction {
    guard let i = index(physical) else { return .notManaged }
    if counts[i] < .max { counts[i] += 1 }
    let bit = UInt64(1) << i
    if poisoned & bit != 0 { return .alreadyPoisoned }  // Never copy data after a fatal report.
    guard counts[i] > threshold || arena.retired & bit != 0 else { return .counted }
    arena.retired |= bit
    return arena.occupied & bit == 0 ? .retiredFree : .evacuate
  }

  /// Classify from authoritative reverse mappings, never from the privilege
  /// of the faulting instruction. Unknown, mixed or kernel owners must panic.
  /// The caller must escalate an unmanaged fatal error to its actual owner.
  public mutating func uncorrectable(at physical: UInt64, use: (UInt64) -> FrameUse) -> PageErrorAction {
    guard let i = index(physical) else { return .notManaged }
    let bit = UInt64(1) << i
    poisoned |= bit
    arena.retired |= bit
    guard arena.occupied & bit != 0 else { return .retiredFree }
    return use(arena.base + UInt64(i) * arena.pageSize) == .userMappingsOnly
      ? .terminateUserMappings : .kernelPanic
  }
}
