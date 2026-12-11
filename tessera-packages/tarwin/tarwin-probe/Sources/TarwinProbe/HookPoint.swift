import Synchronization

// §27.3/§27.4 hook points: the kernel side of "attached to a kernel hook".
// A hook point is one place in the kernel where a probe can run (one
// tracepoint, one exported function's entry, the scheduler's event site, one
// interface's ingress filter, ...). Kernel packages keep a pointer to their
// point and call it on the hot path; the attach transaction first claims a
// point for its verified image, arms that claim into hit-facing publication
// only after the transaction succeeds, and detach unpublishes and drains it.

/// The native probe entry returns one machine word: the verdict kind in bits
/// 0-7 and its operand (endpoint identifier or mark) in bits 8-63. `none`,
/// `pass` and `drop` carry no operand; any other spelling is not a verdict.
public enum ProbeNativeVerdict {
  public static let operandLimit: UInt64 = 1 << 56

  @inlinable @inline(__always)
  public static func decode(_ word: UInt64) -> ProbeVerdict? {
    let operand = word >> 8
    switch word & 0xff {
    case 0: return operand == 0 ? ProbeVerdict.none : nil
    case 1: return operand == 0 ? .pass : nil
    case 2: return operand == 0 ? .drop : nil
    case 3: return .redirect(operand)
    case 4: return .mark(operand)
    default: return nil
    }
  }

  /// The word a compiled probe returns for `verdict`, or nil when the
  /// operand cannot be represented.
  public static func encode(_ verdict: ProbeVerdict) -> UInt64? {
    switch verdict {
    case .none: return 0
    case .pass: return 1
    case .drop: return 2
    case .redirect(let endpoint):
      return endpoint < operandLimit ? (endpoint << 8) | 3 : nil
    case .mark(let mark):
      return mark < operandLimit ? (mark << 8) | 4 : nil
    }
  }
}

/// One in-flight counter on its own cache line, so CPUs hitting the same
/// armed hook do not write a shared line.
@usableFromInline
struct ProbeHitShard: ~Copyable, Sendable {
  @usableFromInline let count = Atomic<UInt64>(0)
  let padding: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0, 0, 0)

  @usableFromInline init() {}
}

/// What a packet-filter site does with the packet (§27.3).
public enum ProbePacketDecision: Equatable, Sendable {
  case pass
  case drop
  case redirect(UInt64)
  case mark(UInt64)
}

/// The packet-filter effect of one hook-hit result. Every metered and
/// unmetered integration path must share this exact conversion: no armed
/// probe is a pass, an acceptable verdict is its named effect, and every
/// wrong-family, malformed, over-cost or composition-refused hit is a drop.
/// Keeping the conversion here prevents network and kernel-integration
/// adapters from developing subtly different fail-open behavior.
@inlinable @inline(__always)
public func probePacketDecision(forHit hit: ProbeHitResult) -> ProbePacketDecision {
  switch hit {
  case .inactive: return .pass
  case .completed(.pass): return .pass
  case .completed(.redirect(let endpoint)): return .redirect(endpoint)
  case .completed(.mark(let mark)): return .mark(mark)
  default: return .drop
  }
}

/// Whether an endpoint-filter hit delivers its packet. The armed/unarmed
/// rule is the exact companion of `probePacketDecision(forHit:)`: no armed
/// probe or an accepted pass delivers, while every other verdict and every
/// failed hit refuses delivery.
@inlinable @inline(__always)
public func probeEndpointDelivery(forHit hit: ProbeHitResult) -> Bool {
  switch hit {
  case .inactive, .completed(.pass): return true
  default: return false
  }
}

public struct ProbeHookPoint: ~Copyable, Sendable {
  public static let shardCount: UInt64 = 8

  /// The train-private identifier a signed manifest names (PR-010).
  public let identifier: UInt64
  public let hook: ProbeHook

  /// Image owning the point from the attach transaction's claim until
  /// drainage completes. Ownership alone does not make the image visible;
  /// `published` is the hit-facing publication.
  let owner = Atomic<UInt64>(0)
  /// The image hits may enter; zero when no probe is armed.
  @usableFromInline let published = Atomic<UInt64>(0)
  /// Signed worst-case instruction count of the published image.
  @usableFromInline let bound = Atomic<UInt64>(0)
  /// Hits rejected for context, cost, verdict or composition evidence.
  @usableFromInline let failed = Atomic<UInt64>(0)
  @usableFromInline let shards: InlineArray<8, ProbeHitShard>

  public init?(identifier: UInt64, hook: ProbeHook) {
    guard identifier != 0 else { return nil }
    self.identifier = identifier
    self.hook = hook
    shards = InlineArray { _ in ProbeHitShard() }
  }

  /// True while a probe is armed. One load and one compare.
  @inlinable @inline(__always)
  public var armed: Bool { published.load(ordering: .relaxed) != 0 }

  /// True from the transaction's exclusive claim until drainage completes,
  /// including the interval before arming when no hit can enter.
  public var owned: Bool { owner.load(ordering: .sequentiallyConsistent) != 0 }

  /// Failing hits since boot; the attaching service reads it to notice a
  /// probe whose hits are being rejected.
  public var failureCount: UInt64 { failed.load(ordering: .relaxed) }

  /// Count one hit rejected by the kernel integration before an image could
  /// be entered. The dispatcher increments the same counter for failures it
  /// observes; composition failures such as absent meter evidence are still
  /// failed hits at an armed point even though no image entry is safe.
  @inlinable @inline(__always)
  public borrowing func recordFailedHit() {
    failed.wrappingAdd(1, ordering: .relaxed)
  }

  /// Attach step one: take the point for `image`. Fails while another image
  /// is armed or still draining, so two probes never share a point and a new
  /// image never becomes visible to a hit that entered under the old one.
  public borrowing func claim(image: UInt64) -> Bool {
    guard image != 0 else { return false }
    return owner.compareExchange(
      expected: 0, desired: image, ordering: .sequentiallyConsistent
    ).exchanged
  }

  /// Attach step two: make the claimed image visible to hits with its signed
  /// instruction bound. The bound is stored first; a hit that observes the
  /// image therefore observes that image's bound.
  public borrowing func arm(image: UInt64, worstCaseCost: UInt64) -> Bool {
    guard image != 0, worstCaseCost != 0, worstCaseCost <= ProbeLimit.instructions,
      owner.load(ordering: .sequentiallyConsistent) == image,
      published.load(ordering: .sequentiallyConsistent) == 0
    else { return false }
    bound.store(worstCaseCost, ordering: .sequentiallyConsistent)
    published.store(image, ordering: .sequentiallyConsistent)
    return true
  }

  /// Detach: stop new hits from entering `image`, then report whether every
  /// hit that had already entered has left. False means hits are still in
  /// flight: the image and its maps must stay pinned and the caller calls
  /// again. True is returned exactly once per publication and releases the
  /// point for the next attachment.
  public borrowing func unpublishAndDrain(image: UInt64) -> Bool {
    guard image != 0, owner.load(ordering: .sequentiallyConsistent) == image else {
      return false
    }
    published.store(0, ordering: .sequentiallyConsistent)
    var index = 0
    while index < 8 {
      if shards[index].count.load(ordering: .sequentiallyConsistent) != 0 { return false }
      index += 1
    }
    return owner.compareExchange(
      expected: image, desired: 0, ordering: .sequentiallyConsistent
    ).exchanged
  }

  /// One hook hit. With no probe armed this is one load and one compare and
  /// `context` is never evaluated. Otherwise the hit registers itself on its
  /// CPU's shard, re-reads the published image (so an image unpublished in
  /// between is never entered), builds the context, and runs the image's
  /// entry between two readings of the retired-instruction meter.
  ///
  /// `enter` is the architecture's call into the pinned image: it receives
  /// the image token and the context and returns the native verdict word.
  @inlinable @inline(__always)
  public borrowing func hit(
    cpu: UInt64,
    context: () -> ProbeContext?,
    meter: () -> UInt64,
    enter: (UInt64, borrowing ProbeContext) -> UInt64,
    redirectEndpointValid: (UInt64) -> Bool = { _ in false }
  ) -> ProbeHitResult {
    if published.load(ordering: .relaxed) == 0 { return .inactive }
    let shard = Int(cpu & 7)
    shards[shard].count.wrappingAdd(1, ordering: .sequentiallyConsistent)
    let image = published.load(ordering: .sequentiallyConsistent)
    if image == 0 {
      shards[shard].count.wrappingSubtract(1, ordering: .sequentiallyConsistent)
      return .inactive
    }
    let limit = bound.load(ordering: .relaxed)
    guard let lanes = context(), lanes.hook == hook else {
      shards[shard].count.wrappingSubtract(1, ordering: .sequentiallyConsistent)
      failed.wrappingAdd(1, ordering: .relaxed)
      return .wrongHook
    }
    let before = meter()
    let word = enter(image, lanes)
    let after = meter()
    shards[shard].count.wrappingSubtract(1, ordering: .sequentiallyConsistent)
    if after < before || after - before > limit || after - before > ProbeLimit.instructions {
      failed.wrappingAdd(1, ordering: .relaxed)
      return .budgetExceeded
    }
    guard let verdict = ProbeNativeVerdict.decode(word),
      verdictAccepted(hook, verdict, redirectEndpointValid: redirectEndpointValid)
    else {
      failed.wrappingAdd(1, ordering: .relaxed)
      return .invalidVerdict
    }
    return .completed(verdict)
  }

  /// A hit at an observing site (every hook family except the two filters).
  /// The probe's only effects are the map and ring writes its helpers made;
  /// nothing is returned to the kernel path, whatever the hit's outcome.
  @inlinable @inline(__always)
  public borrowing func observe(
    cpu: UInt64,
    context: () -> ProbeContext?,
    meter: () -> UInt64,
    enter: (UInt64, borrowing ProbeContext) -> UInt64
  ) {
    _ = hit(cpu: cpu, context: context, meter: meter, enter: enter)
  }

  /// A hit at a packet-filter site. No armed probe passes the packet; a probe
  /// that ran but produced no acceptable verdict drops it.
  @inlinable @inline(__always)
  public borrowing func filterPacket(
    cpu: UInt64,
    context: () -> ProbeContext?,
    meter: () -> UInt64,
    enter: (UInt64, borrowing ProbeContext) -> UInt64,
    redirectEndpointValid: (UInt64) -> Bool
  ) -> ProbePacketDecision {
    return probePacketDecision(
      forHit: hit(
        cpu: cpu, context: context, meter: meter, enter: enter,
        redirectEndpointValid: redirectEndpointValid))
  }

  /// A hit at an endpoint-filter site: true delivers the packet. No armed
  /// probe delivers; a probe that produced no acceptable verdict does not.
  @inlinable @inline(__always)
  public borrowing func filterEndpoint(
    cpu: UInt64,
    context: () -> ProbeContext?,
    meter: () -> UInt64,
    enter: (UInt64, borrowing ProbeContext) -> UInt64
  ) -> Bool {
    return probeEndpointDelivery(
      forHit: hit(cpu: cpu, context: context, meter: meter, enter: enter))
  }
}

/// Every hook point of the running kernel, in fixed storage reserved at boot.
/// There are no loadable modules, so points are registered once during
/// startup and never removed; an identifier is the point's position plus one,
/// which makes the attach path's lookup one bounds check and one index.
public struct ProbeHookDirectory: ~Copyable {
  let points: UnsafeMutablePointer<ProbeHookPoint>
  public let capacity: UInt64
  public private(set) var count: UInt64 = 0

  /// Bytes of storage `capacity` points need.
  public static func storageBytes(capacity: UInt64) -> UInt64? {
    let stride = UInt64(MemoryLayout<ProbeHookPoint>.stride)
    guard capacity != 0, capacity <= UInt64(Int.max) / stride else { return nil }
    return capacity * stride
  }

  /// `storage` is pinned kernel memory that outlives every hook site. Its
  /// size fixes the capacity; a misaligned or too-small region is refused.
  public init?(storage: UnsafeMutableRawBufferPointer) {
    let stride = MemoryLayout<ProbeHookPoint>.stride
    guard let base = storage.baseAddress, storage.count >= stride,
      UInt(bitPattern: base) % UInt(MemoryLayout<ProbeHookPoint>.alignment) == 0
    else { return nil }
    points = base.bindMemory(to: ProbeHookPoint.self, capacity: storage.count / stride)
    capacity = UInt64(storage.count / stride)
  }

  /// Register the next hook point during startup and return its identifier,
  /// or nil when the reserved storage is full.
  public mutating func register(_ hook: ProbeHook) -> UInt64? {
    guard count < capacity, let point = ProbeHookPoint(identifier: count + 1, hook: hook)
    else { return nil }
    (points + Int(count)).initialize(to: point)
    count += 1
    return count
  }

  /// The stable address of a registered point, for the hook site to keep.
  public func point(_ identifier: UInt64) -> UnsafePointer<ProbeHookPoint>? {
    guard identifier != 0, identifier <= count else { return nil }
    return UnsafePointer(points + Int(identifier - 1))
  }

  /// The family of a registered point; nil for an identifier that names none.
  public func hook(_ identifier: UInt64) -> ProbeHook? {
    guard let point = point(identifier) else { return nil }
    return point.pointee.hook
  }
}
