import TarwinTime

/// The two clock bases a per-CPU architectural comparator can be programmed
/// from while the system is awake. UTC deadlines are translated to Boot by
/// their owning clock domain before publication here; CPU-time deadlines use
/// the continuous-execution checkpoint conversion and are then Monotonic.
public enum DeepDeadlineDomain: UInt8, Equatable, Sendable {
  case monotonic = 1
  case boot = 2
}

/// Kernel-private registration key. It is never a handle and never crosses
/// a process boundary; it only protects a subsystem against canceling or
/// republishing a slot that was reused after unregistration.
public struct DeepDeadlineKey: Equatable, Sendable {
  let owner, generation: UInt64
  let index: Int
}

/// What one source currently owes the per-CPU comparator. `unavailable` is
/// not a deadline and is never dropped into the heaps: it means the source
/// knows that a timer exists but cannot currently prove the instant it must
/// be retested at (for example inconsistent CPU-accounting evidence). The
/// tickless planner still programs every concrete window it has, while the
/// idle governor must treat the presence of this state as a zero-length
/// idle prediction until the owner recomputes and republishes.
public enum DeepDeadlinePublication: Equatable, Sendable {
  case none
  case windowEnd(UInt64)
  case unavailable
}

/// Backing slot for one deadline source. A source is a subsystem's already
/// coalesced earliest window (for example one timer-object shard or one
/// scheduler sleep queue), never an individual user timer. `windowEnd` is
/// the end of that source's earliest coalescing window in its own clock.
public struct DeepDeadlineSlot {
  fileprivate var token: UInt64 = 0
  fileprivate var generation: UInt64 = 0
  fileprivate var windowEnd: UInt64 = 0
  fileprivate var domain: DeepDeadlineDomain = .monotonic
  fileprivate var unavailable = false
  fileprivate var next = -1
  fileprivate var byMonotonic = 0
  fileprivate var byBoot = 0
  fileprivate var monotonicPosition = -1
  fileprivate var bootPosition = -1

  @_semantics("tarwin.context.any")
  public init() {}
}

/// The earliest deadline a center has to program, carried to a common Boot
/// instant. `windowEnd` stays in the source domain so the owner can audit
/// exactly what it published; `boot` is what tickless programming compares.
public struct DeepNextDeadline: Equatable, Sendable {
  /// The live registration whose publication formed this root. Interrupt
  /// dispatch uses it only inside the lane serialization that sampled the
  /// center; it is kernel-private evidence, not a user handle.
  public let source: DeepDeadlineKey
  public let domain: DeepDeadlineDomain
  public let windowEnd: UInt64
  public let boot: UInt64
  public let due: Bool

  @_semantics("tarwin.context.any")
  public init(
    source: DeepDeadlineKey, domain: DeepDeadlineDomain, windowEnd: UInt64,
    boot: UInt64, due: Bool
  ) {
    self.source = source
    self.domain = domain
    self.windowEnd = windowEnd
    self.boot = boot
    self.due = due
  }
}

/// Fixed-storage cross-subsystem timer coalescer for one CPU.
///
/// Every subsystem keeps its own timers in its own indexed heaps. When the
/// earliest closing window of one per-CPU shard changes, it publishes only
/// that window end here. This center keeps one indexed minimum heap per
/// clock base, so publication, withdrawal and the tickless planner are
/// logarithmic or constant in the number of subsystems and never scan either
/// this center or the much larger timer tables behind it.
///
/// Serialize all mutation with the same per-CPU lock/interrupt masking that
/// serializes the subsystems' publications and comparator programming.
@safe
public struct DeepDeadlineCenter: ~Copyable {
  private let owner: UInt64
  private let slots: UnsafeMutableBufferPointer<DeepDeadlineSlot>
  private var nextGeneration: UInt64 = 1
  private var free = 0
  private var monotonicCount = 0
  private var bootCount = 0
  public private(set) var count = 0
  /// Registered sources whose next instant cannot currently be proven.
  /// Their uncertainty is independent of any concrete deadline also known
  /// to the center: it forbids deep idle, never timer programming itself.
  public private(set) var unavailableCount = 0

  @_semantics("tarwin.context.any")
  public var hasUnavailable: Bool { unavailableCount != 0 }

  @_semantics("tarwin.context.any")
  public static var maximumSlots: Int { 65_536 }

  /// Construct over pinned exclusive backing. `identity` is nonzero and is
  /// fresh for every initialization of the backing, including after teardown.
  // Invariant: Stores the caller's storage after checking it is non-empty and
  // builds the free list through the buffer's own indices. The caller of this
  // `@unsafe` initializer vouches that the storage is pinned and exclusively
  // held for the center's lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public init?(storage: UnsafeMutableBufferPointer<DeepDeadlineSlot>, identity: UInt64) {
    guard identity != 0, !storage.isEmpty, storage.count <= Self.maximumSlots else { return nil }
    unsafe slots = unsafe storage
    owner = identity
    for i in storage.indices {
      unsafe slots[i] = DeepDeadlineSlot()
      unsafe slots[i].next = i + 1 == storage.count ? -1 : i + 1
    }
  }

  @_semantics("tarwin.context.any")
  private func isBoot(_ domain: DeepDeadlineDomain) -> Bool { domain == .boot }

  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. `pos` is below the selected heap's count, which never
  // exceeds `slots.count` because every heap entry is a distinct live slot.
  @_semantics("tarwin.context.any")
  private func at(_ pos: Int, boot: Bool) -> Int {
    unsafe boot ? slots[pos].byBoot : slots[pos].byMonotonic
  }

  // Invariant: as `at`. `index` is a live slot index and `pos` a heap
  // position at most the selected heap count.
  @_semantics("tarwin.context.any")
  private func place(_ index: Int, _ pos: Int, boot: Bool) {
    if boot {
      unsafe slots[pos].byBoot = index
      unsafe slots[index].bootPosition = pos
    } else {
      unsafe slots[pos].byMonotonic = index
      unsafe slots[index].monotonicPosition = pos
    }
  }

  // Invariant: as `at`; both indices are live slot indices in the same heap.
  @_semantics("tarwin.context.any")
  private func before(_ lhs: Int, _ rhs: Int) -> Bool {
    let a = unsafe slots[lhs].windowEnd
    let b = unsafe slots[rhs].windowEnd
    if a != b { return a < b }
    let at = unsafe slots[lhs].token
    let bt = unsafe slots[rhs].token
    return at == bt ? lhs < rhs : at < bt
  }

  @_semantics("tarwin.context.any")
  private func repair(_ index: Int, from: Int, size: Int, boot: Bool) {
    var pos = from
    while pos > 0 {
      let parent = (pos - 1) / 2
      let other = at(parent, boot: boot)
      guard before(index, other) else { break }
      place(other, pos, boot: boot)
      pos = parent
    }
    while pos * 2 + 1 < size {
      var child = pos * 2 + 1
      if child + 1 < size && before(at(child + 1, boot: boot), at(child, boot: boot)) { child += 1 }
      let other = at(child, boot: boot)
      guard before(other, index) else { break }
      place(other, pos, boot: boot)
      pos = child
    }
    place(index, pos, boot: boot)
  }

  @_semantics("tarwin.context.any")
  private func count(boot: Bool) -> Int { boot ? bootCount : monotonicCount }

  // Invariant: as `at`. `index` is a live slot whose positions are maintained
  // only by the heap operations serialized with this center.
  @_semantics("tarwin.context.any")
  private func position(of index: Int, boot: Bool) -> Int {
    unsafe boot ? slots[index].bootPosition : slots[index].monotonicPosition
  }

  @_semantics("tarwin.context.any")
  private mutating func insert(_ index: Int, boot: Bool) {
    let size = count(boot: boot)
    repair(index, from: size, size: size + 1, boot: boot)
    if boot { bootCount += 1 } else { monotonicCount += 1 }
  }

  // Invariant: as `at`. `index` is a live slot already present in the heap.
  @_semantics("tarwin.context.any")
  private mutating func removeFromHeap(_ index: Int, boot: Bool) {
    let oldCount = count(boot: boot)
    guard oldCount > 0 else { return }
    let pos = position(of: index, boot: boot)
    guard pos >= 0, pos < oldCount else { return }
    let moved = at(oldCount - 1, boot: boot)
    if boot { bootCount = oldCount - 1 } else { monotonicCount = oldCount - 1 }
    if pos < oldCount - 1 {
      repair(moved, from: pos, size: oldCount - 1, boot: boot)
    }
    if boot { unsafe slots[index].bootPosition = -1 }
    else { unsafe slots[index].monotonicPosition = -1 }
  }

  // Invariant: `slots` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. The key's index is checked against `slots.indices`
  // before the slot's generation is read.
  @_semantics("tarwin.context.any")
  private func owns(_ key: DeepDeadlineKey) -> Bool {
    unsafe key.owner == owner && slots.indices.contains(key.index)
      && slots[key.index].generation == key.generation
  }

  /// Register one deadline source. `token` is the subsystem's stable nonzero
  /// identity for diagnostics and deterministic heap ordering; it is not
  /// trusted for isolation. The key is required for every later mutation.
  // Invariant: `free >= 0` is checked, and the free list links only indices
  // of `slots`: the initializer built it and `unregister` alone extends it.
  @_semantics("tarwin.context.any")
  public mutating func register(token: UInt64, domain: DeepDeadlineDomain) -> DeepDeadlineKey? {
    guard token != 0, free >= 0, nextGeneration != 0 else { return nil }
    let i = free
    free = unsafe slots[i].next
    unsafe slots[i].token = token
    unsafe slots[i].generation = nextGeneration
    unsafe slots[i].domain = domain
    unsafe slots[i].windowEnd = 0
    unsafe slots[i].unavailable = false
    unsafe slots[i].next = -1
    let key = DeepDeadlineKey(owner: owner, generation: nextGeneration, index: i)
    nextGeneration &+= 1 // zero permanently closes this backing to new sources
    count += 1
    return key
  }

  /// Publish, withdraw or mark unproven this source's earliest closing
  /// coalescing window. A window value is the end of the window, not the
  /// exact deadline: owners have already applied their callers' slack.
  /// Republishing is one indexed heap repair, withdrawal one indexed
  /// removal, and uncertainty one flag transition plus that same removal.
  // Invariant: `owns(key)` checked the key's index against `slots.indices`
  // and its generation against the live slot before any use.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func publish(
    _ key: DeepDeadlineKey, publication: DeepDeadlinePublication
  ) -> Bool {
    guard owns(key) else { return false }
    let i = key.index
    let boot = unsafe isBoot(slots[i].domain)
    let wasUnavailable = unsafe slots[i].unavailable
    switch publication {
    case .windowEnd(let windowEnd):
      if wasUnavailable {
        unsafe slots[i].unavailable = false
        unavailableCount -= 1
      }
      unsafe slots[i].windowEnd = windowEnd
      let pos = position(of: i, boot: boot)
      if pos >= 0 {
        repair(i, from: pos, size: count(boot: boot), boot: boot)
      } else {
        insert(i, boot: boot)
      }
    case .none:
      if position(of: i, boot: boot) >= 0 { removeFromHeap(i, boot: boot) }
      if wasUnavailable {
        unsafe slots[i].unavailable = false
        unavailableCount -= 1
      }
    case .unavailable:
      if position(of: i, boot: boot) >= 0 { removeFromHeap(i, boot: boot) }
      if !wasUnavailable {
        unsafe slots[i].unavailable = true
        unavailableCount += 1
      }
    }
    return true
  }

  /// Compatibility spelling for owners that only carry concrete windows.
  /// New CPU-accounting and conversion owners use the publication form so
  /// an unavailable conversion is never silently dropped.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func publish(_ key: DeepDeadlineKey, windowEnd: UInt64?) -> Bool {
    if let windowEnd {
      publish(key, publication: .windowEnd(windowEnd))
    } else {
      publish(key, publication: .none)
    }
  }

  /// The clock base of a live registration, or nil for a foreign/reused key.
  /// Owners use this to fail closed when a projection helper requires a
  /// particular center domain; the key remains kernel-private either way.
  // Invariant: as `publish`.
  @_semantics("tarwin.context.any")
  public func domain(of key: DeepDeadlineKey) -> DeepDeadlineDomain? {
    guard owns(key) else { return nil }
    return unsafe slots[key.index].domain
  }

  /// The stable nonzero token of a live registration, or nil for a
  /// foreign/reused key. Owners that make the token positive queue-identity
  /// evidence use this to prove that the key and queue name the same source
  /// before trusting a projection as that queue's evidence.
  // Invariant: as `publish`.
  @_semantics("tarwin.context.any")
  public func token(of key: DeepDeadlineKey) -> UInt64? {
    guard owns(key) else { return nil }
    return unsafe slots[key.index].token
  }

  /// Remove the registration and any publication it holds. Later use of the
  /// old key fails because the slot generation advances on reuse.
  // Invariant: as `publish`.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func unregister(_ key: DeepDeadlineKey) -> Bool {
    guard owns(key) else { return false }
    let i = key.index
    let boot = unsafe isBoot(slots[i].domain)
    if position(of: i, boot: boot) >= 0 { removeFromHeap(i, boot: boot) }
    if unsafe slots[i].unavailable {
      unsafe slots[i].unavailable = false
      unavailableCount -= 1
    }
    unsafe slots[i].generation = 0
    unsafe slots[i].token = 0
    unsafe slots[i].windowEnd = 0
    unsafe slots[i].next = free
    free = i
    count -= 1
    return true
  }

  // Invariant: a nonzero heap count means heap position zero holds a live
  // slot index, by the indexed insertion/removal invariants above.
  @_semantics("tarwin.context.any")
  private func rootIndex(_ domain: DeepDeadlineDomain) -> Int? {
    let boot = isBoot(domain)
    guard count(boot: boot) != 0 else { return nil }
    return at(0, boot: boot)
  }

  /// Earliest closing window among sources of one clock base.
  // Invariant: as `rootIndex`.
  @_semantics("tarwin.context.any")
  public func nextWindowEnd(_ domain: DeepDeadlineDomain) -> UInt64? {
    guard let index = rootIndex(domain) else { return nil }
    return unsafe slots[index].windowEnd
  }

  @_semantics("tarwin.context.any")
  private func bootInstant(
    _ domain: DeepDeadlineDomain, windowEnd: UInt64, at now: SystemTime
  ) -> UInt64? {
    switch domain {
    case .boot: return windowEnd
    case .monotonic:
      let delta = windowEnd <= now.monotonic ? 0 : windowEnd - now.monotonic
      return delta <= .max - now.boot ? now.boot + delta : nil
    }
  }

  // Invariant: as `rootIndex`; `index` is a live slot index, so the reads of
  // `slots[index]` below stay inside the pinned backing.
  @_semantics("tarwin.context.any")
  private func candidate(_ domain: DeepDeadlineDomain, at now: SystemTime) -> DeepNextDeadline? {
    guard let index = rootIndex(domain) else { return nil }
    let end = unsafe slots[index].windowEnd
    guard let boot = bootInstant(domain, windowEnd: end, at: now) else { return nil }
    let source = DeepDeadlineKey(
      owner: owner, generation: unsafe slots[index].generation, index: index)
    return DeepNextDeadline(
      source: source, domain: domain, windowEnd: end, boot: boot, due: boot <= now.boot)
  }

  /// The earlier of the two clock bases carried to Boot time. A monotonic
  /// deadline is converted through the sample's current Boot-minus-Monotonic
  /// offset, so sleep does not require rebasing the center: after resume the
  /// next sample has the new offset and the same source window converts to
  /// the correct later Boot instant. The two domains are examined explicitly
  /// rather than through a temporary array: this is interrupt-path code and
  /// allocates nothing.
  @_semantics("tarwin.context.any")
  public func next(at now: SystemTime) -> DeepNextDeadline? {
    guard let monotonic = candidate(.monotonic, at: now) else {
      return candidate(.boot, at: now)
    }
    guard let boot = candidate(.boot, at: now) else { return monotonic }
    if boot.boot < monotonic.boot
      || (boot.boot == monotonic.boot && boot.domain.rawValue < monotonic.domain.rawValue)
    {
      return boot
    }
    return monotonic
  }
}
