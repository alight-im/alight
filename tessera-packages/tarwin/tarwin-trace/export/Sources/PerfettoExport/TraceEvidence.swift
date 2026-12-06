import TarwinTrace

// The trace service's one fan-in of live kernel and user evidence. Kernel
// rings keep OB-114's fair composition as one source; every attached user
// ring is another source. One allocator lives for the whole export stream, so
// kernel tracks, user-thread tracks and interned user counters can never
// collide even as user rings come and go.

/// The service's token for one attached user trace ring. A token names both
/// the fixed slot and that slot's generation, so detaching one ring can never
/// make an older token detach a later occupant of the same slot.
public struct PerfettoTraceEvidenceUserToken: Equatable, Sendable {
  public let slot: Int
  public let generation: UInt64
}

private final class PerfettoTraceEvidenceUserRing {
  let mappingBase: UInt
  var ring: PerfettoUserTraceRing

  init(mappingBase: UInt, ring: consuming PerfettoUserTraceRing) {
    self.mappingBase = mappingBase
    self.ring = ring
  }

  var track: UInt64 { ring.declaration.uuid }
  var consumed: UInt64 { ring.consumed }
  var dropped: UInt64 { ring.dropped }

  func step(
    allocator: inout PerfettoTrackAllocator, sink: ([UInt8]) -> Bool
  ) -> DrainResult {
    ring.step(allocator: &allocator, sink: sink)
  }
}

/// One bounded, fair export pump over the kernel evidence of a boot image and
/// a changing population of per-thread user trace rings.
///
/// The kernel log and every CPU ring are OB-114's nested fair source. Each
/// active user ring is one peer of that source: no continually busy user ring
/// can starve the kernel evidence, and no busy kernel can starve a user ring.
/// User slots are fixed at construction, while attachment, detachment and
/// empty-slot skipping are indexed operations rather than scans of the fixed
/// table. Detaching a ring ends its consumption without replaying or
/// reallocating its track UUID. Track UUIDs are deliberately never reused
/// within one output stream.
public struct PerfettoTraceEvidence: ~Copyable {
  private var allocator: PerfettoTrackAllocator
  private var kernel: PerfettoKernelEvidence
  private var users: [PerfettoTraceEvidenceUserRing?]
  private var generations: [UInt64]
  private var activeByBase: [UInt: Int] = [:]
  private var freeSlots: [Int] = []
  private var previousActive: [Int]
  private var nextActive: [Int]
  private var firstActive = -1
  private var lastActive = -1
  /// -1 is the nested kernel source; any other value is one active user slot.
  private var nextSource = -1
  /// User rings detached after malformed evidence. Monotonic service evidence,
  /// never a resettable debugging convenience.
  private var malformedDetachments: UInt64 = 0

  /// Bind the kernel rings and allocate `userCapacity` empty user slots.
  /// `counterCapacity` is the service-wide bound of interned user counters.
  /// Nil when the kernel evidence or allocator is invalid. The caller keeps
  /// every ring mapping alive while the corresponding ring is attached.
  public init?(
    logMapping: UnsafeMutableRawBufferPointer,
    traceMappings: [UnsafeMutableRawBufferPointer],
    userCapacity: Int,
    counterCapacity: Int,
    firstTrack: UInt64 = 1
  ) {
    guard userCapacity >= 0,
      var allocator = PerfettoTrackAllocator(
        firstTrack: firstTrack, counterCapacity: counterCapacity),
      let kernel = PerfettoKernelEvidence(
        logMapping: logMapping, traceMappings: traceMappings, allocator: &allocator)
    else { return nil }
    var users: [PerfettoTraceEvidenceUserRing?] = []
    users.reserveCapacity(userCapacity)
    for _ in 0..<userCapacity { users.append(nil) }
    self.allocator = allocator
    self.kernel = kernel
    self.users = users
    generations = [UInt64](repeating: 1, count: userCapacity)
    freeSlots = userCapacity == 0
      ? [] : [Int](stride(from: userCapacity - 1, through: 0, by: -1))
    previousActive = [Int](repeating: -1, count: userCapacity)
    nextActive = [Int](repeating: -1, count: userCapacity)
  }

  /// The Perfetto track of the kernel log.
  public var logTrack: UInt64 { kernel.logTrack }

  /// The CPUs whose kernel rings this export serves.
  public var cpus: [UInt64] { kernel.cpus }

  /// The Perfetto track of one kernel CPU ring.
  public func track(cpu: UInt64) -> UInt64? { kernel.track(cpu: cpu) }

  /// The number of user rings currently attached.
  public var activeUserCount: Int { activeByBase.count }

  /// Records accepted from the kernel log.
  public var logConsumed: UInt64 { kernel.logConsumed }
  /// Records accepted from every kernel CPU ring together.
  public var kernelTraceConsumed: UInt64 { kernel.traceConsumed }
  /// Records the kernel log ring counted lost before the service took them.
  public var logLost: UInt64 { kernel.logLost }
  /// Records every kernel CPU ring counted lost before the service took them.
  public var kernelTraceLost: UInt64 { kernel.traceLost }
  /// User rings this export detached after malformed evidence. The count is
  /// service evidence of input loss alongside the Perfetto loss markers whose
  /// output acceptance caused the detachments.
  public var malformedUserDetachments: UInt64 { malformedDetachments }

  private func userRing(
    _ token: PerfettoTraceEvidenceUserToken
  ) -> PerfettoTraceEvidenceUserRing? {
    guard users.indices.contains(token.slot), generations[token.slot] == token.generation
    else { return nil }
    return users[token.slot]
  }

  /// The track of an attached user ring, or nil when `token` is stale or not
  /// part of this composition.
  public func userTrack(_ token: PerfettoTraceEvidenceUserToken) -> UInt64? {
    userRing(token)?.track
  }

  /// The attached user ring's absolute consumer cursor. A replacement
  /// attachment starts at the published tail, so this is not a count of only
  /// the records accepted since that attachment was created.
  public func userConsumed(_ token: PerfettoTraceEvidenceUserToken) -> UInt64? {
    userRing(token)?.consumed
  }

  /// Enabled events the attached user ring's producer counted as dropped.
  public func userDropped(_ token: PerfettoTraceEvidenceUserToken) -> UInt64? {
    userRing(token)?.dropped
  }

  /// Attach one canonical user trace ring. Nil when there is no free fixed
  /// slot, the mapping is not canonical, the same mapping is already attached,
  /// or the service allocator cannot allocate its thread track. Attachment
  /// resumes at the ring's published tail through OB-115, never at zero.
  public mutating func attachUserTrace(
    mapping: UnsafeMutableRawBufferPointer,
    label: String
  ) -> PerfettoTraceEvidenceUserToken? {
    guard let base = mapping.baseAddress else { return nil }
    let mappingBase = UInt(bitPattern: base)
    guard activeByBase[mappingBase] == nil, let slot = freeSlots.popLast() else { return nil }
    guard let ring = PerfettoUserTraceRing(
      mapping: mapping, allocator: &allocator, label: label)
    else {
      freeSlots.append(slot)
      return nil
    }
    users[slot] = PerfettoTraceEvidenceUserRing(mappingBase: mappingBase, ring: ring)
    activeByBase[mappingBase] = slot
    previousActive[slot] = lastActive
    nextActive[slot] = -1
    if lastActive == -1 {
      firstActive = slot
    } else {
      nextActive[lastActive] = slot
    }
    lastActive = slot
    return PerfettoTraceEvidenceUserToken(slot: slot, generation: generations[slot])
  }

  /// Detach one attached user ring. False when the token is stale or names no
  /// active ring. Detachment does not drain or write the ring: the service
  /// must drain what it needs before releasing the mapping. The ring's track
  /// UUID is retired with it and is never reused for a later attachment.
  @discardableResult
  public mutating func detachUserTrace(_ token: PerfettoTraceEvidenceUserToken) -> Bool {
    guard users.indices.contains(token.slot), generations[token.slot] == token.generation,
      let detached = users[token.slot]
    else { return false }
    users[token.slot] = nil
    activeByBase[detached.mappingBase] = nil
    // The generation domain never wraps. A slot whose last generation is
    // detached is retired rather than making a token from 2^64 attachments ago
    // valid again; generation zero is the reserved retired state.
    if generations[token.slot] == UInt64.max {
      generations[token.slot] = 0
    } else {
      generations[token.slot] += 1
    }

    let slot = token.slot
    let previous = previousActive[slot]
    let next = nextActive[slot]
    if previous == -1 {
      firstActive = next
    } else {
      nextActive[previous] = next
    }
    if next == -1 {
      lastActive = previous
    } else {
      previousActive[next] = previous
    }
    previousActive[slot] = -1
    nextActive[slot] = -1
    if generations[slot] != 0 { freeSlots.append(slot) }
    if nextSource == slot { nextSource = next }
    return true
  }

  /// The source after `source` in the repeating fair order. The nested kernel
  /// source is first; active user rings follow in attachment order.
  private func sourceAfter(_ source: Int) -> Int {
    if source == -1 { return firstActive == -1 ? -1 : firstActive }
    return nextActive[source]
  }

  /// Export at most one record from the next fair source. `.progress` means
  /// one shared ring accepted one complete event packet or the export accepted
  /// one data-loss marker; `.empty` means the kernel composition and every
  /// active user ring were empty. Backpressure leaves the fair cursor at that
  /// source. Malformed kernel evidence remains fail-closed because kernel ring
  /// memory is kernel-owned and its corruption indicts the exporter's input
  /// composition. Malformed user evidence is different: user memory is writable
  /// by its producer, so one thread must not poison every other thread and the
  /// kernel. The export emits a sequence-level Perfetto loss marker; only after
  /// the sink accepts that marker does it detach the offending ring and move
  /// the fair cursor on. If the marker is backpressured the ring stays attached
  /// and the same loss is retried rather than silently dropped.
  public mutating func step(sink: ([UInt8]) -> Bool) -> DrainResult {
    let sources = activeByBase.count + 1
    var source = nextSource
    var empty = 0
    while empty < sources {
      let result: DrainResult
      if source == -1 {
        result = kernel.step(sink: sink)
      } else {
        guard users.indices.contains(source), let box = users[source] else { return .invalid }
        result = box.step(allocator: &allocator, sink: sink)
      }
      switch result {
      case .empty:
        empty += 1
        source = sourceAfter(source)
      case .progress:
        nextSource = sourceAfter(source)
        return .progress
      case .backpressure:
        nextSource = source
        return .backpressure
      case .invalid:
        guard source != -1 else {
          nextSource = source
          return .invalid
        }
        // The loss itself is output evidence. Do not detach before output
        // acceptance: a temporary output stall must not convert malformed user
        // input into silent loss. The marker needs no track or timestamp, so it
        // cannot invent evidence from bytes already proved malformed.
        guard sink(perfettoLossMarker()) else {
          nextSource = source
          return .backpressure
        }
        let following = sourceAfter(source)
        let token = PerfettoTraceEvidenceUserToken(
          slot: source, generation: generations[source])
        guard detachUserTrace(token) else { return .invalid }
        if malformedDetachments != UInt64.max { malformedDetachments += 1 }
        nextSource = following
        return .progress
      }
    }
    return .empty
  }
}
