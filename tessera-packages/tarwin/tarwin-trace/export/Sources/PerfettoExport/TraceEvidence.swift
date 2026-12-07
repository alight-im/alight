import TarwinTrace

// The trace service's one fan-in of live kernel, user and performance-sample
// evidence. Kernel rings keep OB-114's fair composition as one source; every
// attached user ring or performance-sample ring is another source. One
// allocator lives for the whole export stream, so kernel tracks, user-thread
// tracks, sample-session tracks and interned user counters can never collide
// even as rings come and go.

/// The service's token for one attached user trace ring. A token names both
/// the fixed slot and that slot's generation, so detaching one ring can never
/// make an older token detach a later occupant of the same slot. `thread` is
/// present when the attachment was made through the canonical thread
/// association API; it is service-owned identity, not data read from the
/// writable ring.
public struct PerfettoTraceEvidenceUserToken: Equatable, Sendable {
  public let slot: Int
  public let generation: UInt64
  public let thread: UInt64?

  public init(slot: Int, generation: UInt64, thread: UInt64? = nil) {
    self.slot = slot
    self.generation = generation
    self.thread = thread
  }
}

/// The service's token for one attached performance-sample ring. As with a
/// user-ring token, the generation makes a stale handle incapable of detaching
/// or inspecting a replacement ring in the same fixed slot.
public struct PerfettoTraceEvidenceSampleToken: Equatable, Sendable {
  public let slot: Int
  public let generation: UInt64
}

/// The service's token for one attached kernel-produced fallback user ring.
/// The generation distinguishes stale handles after a slot is reused.
public struct PerfettoTraceEvidenceKernelUserToken: Equatable, Sendable {
  public let slot: Int
  public let generation: UInt64
}

private final class PerfettoTraceEvidenceUserRing {
  let mappingBase: UInt
  let thread: UInt64?
  var ring: PerfettoUserTraceRing

  init(mappingBase: UInt, thread: UInt64?, ring: consuming PerfettoUserTraceRing) {
    self.mappingBase = mappingBase
    self.thread = thread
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

private final class PerfettoTraceEvidenceKernelUserRing {
  let mappingBase: UInt
  var ring: PerfettoKernelUserTraceRing

  init(mappingBase: UInt, ring: consuming PerfettoKernelUserTraceRing) {
    self.mappingBase = mappingBase
    self.ring = ring
  }

  var consumed: UInt64 { ring.consumed }
  var lost: UInt64 { ring.lost }

  func step(
    allocator: inout PerfettoTrackAllocator, sink: ([UInt8]) -> Bool
  ) -> DrainResult {
    ring.step(allocator: &allocator, sink: sink)
  }
}

private final class PerfettoTraceEvidenceSampleRing {
  let mappingBase: UInt
  var ring: PerfettoPerformanceSampleRing

  init(mappingBase: UInt, ring: consuming PerfettoPerformanceSampleRing) {
    self.mappingBase = mappingBase
    self.ring = ring
  }

  var track: UInt64 { ring.track }
  var consumed: UInt64 { ring.consumed }
  var lost: UInt64 { ring.lost }

  func step(sink: ([UInt8]) -> Bool) -> DrainResult {
    ring.step(sink: sink)
  }
}

/// One bounded, fair export pump over the kernel evidence of a boot image and
/// changing populations of per-thread user trace rings, kernel fallback user rings and per-session
/// performance-sample rings.
///
/// The kernel log and every CPU ring are OB-114's nested fair source. Each
/// active user or sample ring is one peer of that source: no continually busy
/// ring can starve the kernel evidence, and no busy kernel can starve a user
/// or sampling session. Slots are fixed at construction, while attachment,
/// detachment and empty-slot skipping are indexed operations rather than scans
/// of the fixed tables. Detaching a ring ends its consumption without
/// replaying or reallocating its track UUID. Track UUIDs are deliberately
/// never reused within one output stream.
///
/// Sample rings are kernel-backed transport memory. The composition that
/// attaches one must therefore enforce the ring's ownership boundary; corrupt
/// or timestamp-regressing sample bytes are fail-closed input evidence, not a
/// producer-misbehavior class the exporter may silently isolate. Writable user
/// trace rings receive OB-134's loss-marker and detachment behavior instead.
public struct PerfettoTraceEvidence: ~Copyable {
  private var allocator: PerfettoTrackAllocator
  private var kernel: PerfettoKernelEvidence
  private var users: [PerfettoTraceEvidenceUserRing?]
  private var samples: [PerfettoTraceEvidenceSampleRing?]
  private var kernelUsers: [PerfettoTraceEvidenceKernelUserRing?]
  private let kernelUserThreads: PerfettoKernelUserTraceThreads
  private let userCapacity: Int
  private let sampleCapacity: Int
  private let kernelUserCapacity: Int
  /// Generations indexed by fair-source slot: user slot `n` is `n`; sample
  /// slot `n` is `userCapacity + n`. Zero is the retired generation.
  private var generations: [UInt64]
  /// Mapping base to fair-source slot. One table prevents the same bytes from
  /// becoming both a user ring and a sample ring in one output stream.
  private var activeByBase: [UInt: Int] = [:]
  /// Boot-unique thread KOID to active user-slot index for canonical thread
  /// attachments. The table has at most `userCapacity` entries and makes a
  /// duplicate association an indexed refusal rather than a scan of ring slots.
  private var activeThreadSlots: [UInt64: Int] = [:]
  private var freeUserSlots: [Int] = []
  private var freeSampleSlots: [Int] = []
  private var freeKernelUserSlots: [Int] = []
  private var activeUsers = 0
  private var activeSamples = 0
  private var activeKernelUsers = 0
  private var previousActive: [Int]
  private var nextActive: [Int]
  private var firstActive = -1
  private var lastActive = -1
  /// -1 is the nested kernel source; any other value is one active user or
  /// sample fair-source slot.
  private var nextSource = -1
  /// User rings detached after malformed evidence. Monotonic service evidence,
  /// never a resettable debugging convenience.
  private var malformedDetachments: UInt64 = 0

  /// Bind the kernel rings and allocate `userCapacity` empty user slots and
  /// `sampleCapacity` empty performance-sample slots. `counterCapacity` is the
  /// service-wide bound of interned user counters. Nil when the kernel evidence
  /// or allocator is invalid. The caller keeps every ring mapping alive while
  /// the corresponding ring is attached.
  public init?(
    logMapping: UnsafeMutableRawBufferPointer,
    traceMappings: [UnsafeMutableRawBufferPointer],
    userCapacity: Int,
    counterCapacity: Int,
    sampleCapacity: Int = 0,
    kernelUserCapacity: Int = 0,
    kernelUserThreadCapacity: Int = 4096,
    firstTrack: UInt64 = 1
  ) {
    guard userCapacity >= 0, sampleCapacity >= 0, kernelUserCapacity >= 0,
      userCapacity <= Int.max - sampleCapacity,
      userCapacity + sampleCapacity <= Int.max - kernelUserCapacity,
      var allocator = PerfettoTrackAllocator(
        firstTrack: firstTrack, counterCapacity: counterCapacity),
      let kernel = PerfettoKernelEvidence(
        logMapping: logMapping, traceMappings: traceMappings, allocator: &allocator),
      let kernelUserThreads = PerfettoKernelUserTraceThreads(
        capacity: kernelUserThreadCapacity)
    else { return nil }
    var users: [PerfettoTraceEvidenceUserRing?] = []
    users.reserveCapacity(userCapacity)
    for _ in 0..<userCapacity { users.append(nil) }
    var samples: [PerfettoTraceEvidenceSampleRing?] = []
    samples.reserveCapacity(sampleCapacity)
    for _ in 0..<sampleCapacity { samples.append(nil) }
    var kernelUsers: [PerfettoTraceEvidenceKernelUserRing?] = []
    kernelUsers.reserveCapacity(kernelUserCapacity)
    for _ in 0..<kernelUserCapacity { kernelUsers.append(nil) }
    self.allocator = allocator
    self.kernel = kernel
    self.users = users
    self.samples = samples
    self.kernelUsers = kernelUsers
    self.kernelUserThreads = kernelUserThreads
    self.userCapacity = userCapacity
    self.sampleCapacity = sampleCapacity
    self.kernelUserCapacity = kernelUserCapacity
    let slots = userCapacity + sampleCapacity + kernelUserCapacity
    generations = [UInt64](repeating: 1, count: slots)
    freeUserSlots = userCapacity == 0
      ? [] : [Int](stride(from: userCapacity - 1, through: 0, by: -1))
    freeSampleSlots = sampleCapacity == 0
      ? [] : [Int](stride(from: sampleCapacity - 1, through: 0, by: -1))
    freeKernelUserSlots = kernelUserCapacity == 0
      ? [] : [Int](stride(from: kernelUserCapacity - 1, through: 0, by: -1))
    previousActive = [Int](repeating: -1, count: slots)
    nextActive = [Int](repeating: -1, count: slots)
    activeThreadSlots.reserveCapacity(userCapacity)
  }

  /// The Perfetto track of the kernel log.
  public var logTrack: UInt64 { kernel.logTrack }

  /// The CPUs whose kernel rings this export serves.
  public var cpus: [UInt64] { kernel.cpus }

  /// The Perfetto track of one kernel CPU ring.
  public func track(cpu: UInt64) -> UInt64? { kernel.track(cpu: cpu) }

  /// The number of user rings currently attached.
  public var activeUserCount: Int { activeUsers }
  /// The number of performance-sample rings currently attached.
  public var activeSampleCount: Int { activeSamples }
  /// The number of kernel-produced fallback user rings currently attached.
  public var activeKernelUserCount: Int { activeKernelUsers }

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

  private func sampleSource(_ slot: Int) -> Int { userCapacity + slot }
  private func kernelUserSource(_ slot: Int) -> Int { userCapacity + sampleCapacity + slot }

  private func sampleRing(
    _ token: PerfettoTraceEvidenceSampleToken
  ) -> PerfettoTraceEvidenceSampleRing? {
    guard samples.indices.contains(token.slot) else { return nil }
    let source = sampleSource(token.slot)
    guard generations[source] == token.generation else { return nil }
    return samples[token.slot]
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

  private func kernelUserRing(
    _ token: PerfettoTraceEvidenceKernelUserToken
  ) -> PerfettoTraceEvidenceKernelUserRing? {
    guard kernelUsers.indices.contains(token.slot) else { return nil }
    let source = kernelUserSource(token.slot)
    guard generations[source] == token.generation else { return nil }
    return kernelUsers[token.slot]
  }

  /// The absolute consumer cursor of an attached kernel-produced fallback ring.
  public func kernelUserConsumed(_ token: PerfettoTraceEvidenceKernelUserToken) -> UInt64? {
    kernelUserRing(token)?.consumed
  }

  /// Events the fallback ring's kernel producer counted as lost.
  public func kernelUserLost(_ token: PerfettoTraceEvidenceKernelUserToken) -> UInt64? {
    kernelUserRing(token)?.lost
  }

  /// The track of an attached performance-sample ring, or nil when `token` is
  /// stale or not part of this composition.
  public func sampleTrack(_ token: PerfettoTraceEvidenceSampleToken) -> UInt64? {
    sampleRing(token)?.track
  }

  /// The attached sample ring's absolute consumer byte cursor.
  public func sampleConsumed(_ token: PerfettoTraceEvidenceSampleToken) -> UInt64? {
    sampleRing(token)?.consumed
  }

  /// Samples the attached ring's shared producer counted as lost.
  public func sampleLost(_ token: PerfettoTraceEvidenceSampleToken) -> UInt64? {
    sampleRing(token)?.lost
  }

  /// Put `source` at the end of the dense active-source list. The list links
  /// only occupied slots, so an export step never scans empty fixed capacity.
  private mutating func linkActive(_ source: Int) {
    previousActive[source] = lastActive
    nextActive[source] = -1
    if lastActive == -1 {
      firstActive = source
    } else {
      nextActive[lastActive] = source
    }
    lastActive = source
  }

  /// Remove `source` from the active-source list and answer the source that
  /// followed it, using the kernel sentinel when the list wrapped there.
  private mutating func unlinkActive(_ source: Int) -> Int {
    let previous = previousActive[source]
    let next = nextActive[source]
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
    previousActive[source] = -1
    nextActive[source] = -1
    if nextSource == source { nextSource = next }
    return next
  }

  /// Retire one occupied slot generation. Generation zero is the reserved
  /// retired state: after 2^64-1 replacements the slot leaves service rather
  /// than making a token from 2^64 attachments ago valid again.
  private mutating func retireGeneration(_ source: Int) -> Bool {
    if generations[source] == UInt64.max {
      generations[source] = 0
      return false
    }
    generations[source] += 1
    return true
  }

  /// Attach one canonical user trace ring whose thread association the
  /// caller represents only in `label`. This compatibility entry point does
  /// not prove that identity to the export; prefer `attachUserTraceThread`
  /// when the service knows the boot-unique thread KOID (the normal case for
  /// a thread creation or adoption record). Nil when there is no free fixed
  /// slot, the mapping is not canonical, the same mapping is already attached,
  /// or the service allocator cannot allocate its thread track. Attachment
  /// resumes at the ring's published tail through OB-115, never at zero.
  public mutating func attachUserTrace(
    mapping: UnsafeMutableRawBufferPointer,
    label: String
  ) -> PerfettoTraceEvidenceUserToken? {
    attachUserTrace(mapping: mapping, label: label, thread: nil)
  }

  /// Attach the canonical user trace ring of boot-unique thread `thread`.
  /// The service owns that identity: it is never read from writable user
  /// memory. One thread can have at most one active ring in this export,
  /// because two tracks for the same execution stream would duplicate or
  /// reorder evidence rather than add information. Every event exported from
  /// the ring carries a numeric `thread` annotation with the same KOID, while
  /// the track label remains human-readable. Nil for KOID zero, a duplicate
  /// active thread association or the ordinary attachment failures.
  public mutating func attachUserTraceThread(
    mapping: UnsafeMutableRawBufferPointer,
    thread: UInt64
  ) -> PerfettoTraceEvidenceUserToken? {
    guard thread != 0, activeThreadSlots[thread] == nil else { return nil }
    return attachUserTrace(
      mapping: mapping, label: "thread \(thread)", thread: thread)
  }

  /// The token of the active canonical ring association for `thread`, or nil
  /// when the thread has no active attachment. The answer is indexed by the
  /// fixed-capacity association table, not by scanning ring slots.
  public func userToken(thread: UInt64) -> PerfettoTraceEvidenceUserToken? {
    guard thread != 0, let slot = activeThreadSlots[thread],
      users.indices.contains(slot), users[slot]?.thread == thread
    else { return nil }
    return PerfettoTraceEvidenceUserToken(
      slot: slot, generation: generations[slot], thread: thread)
  }

  private mutating func attachUserTrace(
    mapping: UnsafeMutableRawBufferPointer,
    label: String,
    thread: UInt64?
  ) -> PerfettoTraceEvidenceUserToken? {
    guard let base = mapping.baseAddress else { return nil }
    let mappingBase = UInt(bitPattern: base)
    guard activeByBase[mappingBase] == nil, let slot = freeUserSlots.popLast() else { return nil }
    let annotations: [(String, UInt64)] = thread.map { [("thread", $0)] } ?? []
    guard let ring = PerfettoUserTraceRing(
      mapping: mapping, allocator: &allocator, label: label, annotations: annotations)
    else {
      freeUserSlots.append(slot)
      return nil
    }
    users[slot] = PerfettoTraceEvidenceUserRing(
      mappingBase: mappingBase, thread: thread, ring: ring)
    activeByBase[mappingBase] = slot
    if let thread { activeThreadSlots[thread] = slot }
    linkActive(slot)
    activeUsers += 1
    return PerfettoTraceEvidenceUserToken(
      slot: slot, generation: generations[slot], thread: thread)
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
    if let thread = detached.thread { activeThreadSlots[thread] = nil }
    let reusable = retireGeneration(token.slot)
    _ = unlinkActive(token.slot)
    if reusable { freeUserSlots.append(token.slot) }
    activeUsers -= 1
    return true
  }

  /// Attach one ring of a canonical kernel-produced fallback user-trace
  /// directory. `mapping` is the whole directory region; `ring` selects the
  /// per-CPU ring. Each ring is an independent fair source, while the export's
  /// one intern table preserves thread identity across migration. Nil when
  /// there is no fixed fallback slot, the directory or ring is malformed, the
  /// ring bytes are already attached, or service thread-interning capacity is
  /// invalid for this composition.
  public mutating func attachKernelUserTrace(
    mapping: UnsafeMutableRawBufferPointer,
    ring ringIndex: UInt64
  ) -> PerfettoTraceEvidenceKernelUserToken? {
    guard let view = KernelUserTraceRingView(mapping: mapping),
      let ringBasePointer = view.ringMappingBase(ringIndex),
      let slot = freeKernelUserSlots.popLast()
    else { return nil }
    let mappingBase = ringBasePointer
    guard activeByBase[mappingBase] == nil else {
      freeKernelUserSlots.append(slot)
      return nil
    }
    guard let ring = PerfettoKernelUserTraceRing(
      mapping: mapping, ring: ringIndex, threads: kernelUserThreads)
    else {
      freeKernelUserSlots.append(slot)
      return nil
    }
    kernelUsers[slot] = PerfettoTraceEvidenceKernelUserRing(mappingBase: mappingBase, ring: ring)
    let source = kernelUserSource(slot)
    activeByBase[mappingBase] = source
    linkActive(source)
    activeKernelUsers += 1
    return PerfettoTraceEvidenceKernelUserToken(slot: slot, generation: generations[source])
  }

  /// Attach every ring of one fallback directory as independent fair sources.
  /// The operation is all-or-nothing: if fixed fallback slots are exhausted
  /// part-way through, every ring already attached by this call is detached in
  /// reverse order and their slot generations retire. A caller that needs a
  /// subset can attach rings individually with `attachKernelUserTrace`.
  public mutating func attachKernelUserTraceDirectory(
    mapping: UnsafeMutableRawBufferPointer
  ) -> [PerfettoTraceEvidenceKernelUserToken]? {
    guard let view = KernelUserTraceRingView(mapping: mapping) else { return nil }
    var attached: [PerfettoTraceEvidenceKernelUserToken] = []
    var ring: UInt64 = 0
    while ring < view.rings {
      guard let token = attachKernelUserTrace(mapping: mapping, ring: ring) else {
        while let rollback = attached.popLast() {
          guard detachKernelUserTrace(rollback) else { return nil }
        }
        return nil
      }
      attached.append(token)
      ring += 1
    }
    return attached
  }

  /// Detach one fallback user ring. Detachment is not a drain and retires no
  /// already-emitted thread track for reuse; stale tokens can never affect a
  /// replacement ring in the same fixed slot.
  @discardableResult
  public mutating func detachKernelUserTrace(
    _ token: PerfettoTraceEvidenceKernelUserToken
  ) -> Bool {
    guard kernelUsers.indices.contains(token.slot) else { return false }
    let source = kernelUserSource(token.slot)
    guard generations[source] == token.generation,
      let detached = kernelUsers[token.slot]
    else { return false }
    kernelUsers[token.slot] = nil
    activeByBase[detached.mappingBase] = nil
    let reusable = retireGeneration(source)
    _ = unlinkActive(source)
    if reusable { freeKernelUserSlots.append(token.slot) }
    activeKernelUsers -= 1
    return true
  }

  /// Attach one canonical performance-sample ring. Nil when there is no free
  /// fixed sample slot, the mapping is not canonical, the same mapping is
  /// already attached as either evidence kind, or the service allocator cannot
  /// allocate its session track. Attachment resumes at the ring's published
  /// byte tail through OB-136's service transport.
  public mutating func attachPerformanceSample(
    mapping: UnsafeMutableRawBufferPointer,
    label: String
  ) -> PerfettoTraceEvidenceSampleToken? {
    guard let base = mapping.baseAddress else { return nil }
    let mappingBase = UInt(bitPattern: base)
    guard activeByBase[mappingBase] == nil, let slot = freeSampleSlots.popLast() else { return nil }
    guard let ring = PerfettoPerformanceSampleRing(
      mapping: mapping, allocator: &allocator, label: label)
    else {
      freeSampleSlots.append(slot)
      return nil
    }
    samples[slot] = PerfettoTraceEvidenceSampleRing(mappingBase: mappingBase, ring: ring)
    let source = sampleSource(slot)
    activeByBase[mappingBase] = source
    linkActive(source)
    activeSamples += 1
    return PerfettoTraceEvidenceSampleToken(slot: slot, generation: generations[source])
  }

  /// Detach one attached performance-sample ring. False when the token is
  /// stale or names no active ring. As with user rings, detachment is not a
  /// drain and retires the track UUID permanently within this output stream.
  @discardableResult
  public mutating func detachPerformanceSample(
    _ token: PerfettoTraceEvidenceSampleToken
  ) -> Bool {
    guard samples.indices.contains(token.slot) else { return false }
    let source = sampleSource(token.slot)
    guard generations[source] == token.generation,
      let detached = samples[token.slot]
    else { return false }
    samples[token.slot] = nil
    activeByBase[detached.mappingBase] = nil
    let reusable = retireGeneration(source)
    _ = unlinkActive(source)
    if reusable { freeSampleSlots.append(token.slot) }
    activeSamples -= 1
    return true
  }

  /// The source after `source` in the repeating fair order. The nested kernel
  /// source is first; active user and sample rings follow in attachment order.
  /// The kernel sentinel is also the end-of-list sentinel, so the order wraps
  /// without a branch or scan.
  private func sourceAfter(_ source: Int) -> Int {
    if source == -1 { return firstActive == -1 ? -1 : firstActive }
    return nextActive[source]
  }

  /// Publish every kernel-backed reader sleeping indication in this export.
  ///
  /// Call this only after `step` has returned `.empty`; then perform one final
  /// `step` scan before sleeping. The kernel log, every CPU trace ring, every
  /// fallback user directory and every performance-sample ring participate.
  /// Writable per-thread user rings deliberately do not: their producers make
  /// no kernel call, so they cannot wake a service and must remain governed by
  /// the service composition's polling or deadline policy. The traversal uses
  /// the dense active-source list, never a scan of empty fixed slots.
  public func announceWaiting() {
    kernel.announceWaiting()
    var source = firstActive
    while source != -1 {
      if source >= userCapacity, source < userCapacity + sampleCapacity {
        let slot = source - userCapacity
        if samples.indices.contains(slot) { samples[slot]?.ring.announceWaiting() }
      } else if source >= userCapacity + sampleCapacity {
        let slot = source - userCapacity - sampleCapacity
        if kernelUsers.indices.contains(slot) { kernelUsers[slot]?.ring.announceWaiting() }
      }
      source = nextActive[source]
    }
  }

  /// Export at most one record from the next fair source. `.progress` means
  /// one shared ring accepted one complete event packet or the export accepted
  /// one data-loss marker; `.empty` means the kernel composition and every
  /// active user and sample ring were empty. Backpressure leaves the fair
  /// cursor at that source. Malformed kernel evidence remains fail-closed
  /// because kernel ring memory is kernel-owned and its corruption indicts the
  /// exporter's input composition. Malformed sample evidence is fail-closed
  /// for the same transport-ownership reason. Malformed user evidence is
  /// different: user memory is writable by its producer, so one thread must
  /// not poison every other thread and the kernel. The export emits a
  /// sequence-level Perfetto loss marker; only after the sink accepts that
  /// marker does it detach the offending ring and move the fair cursor on. If
  /// the marker is backpressured the ring stays attached and the same loss is
  /// retried rather than silently dropped.
  public mutating func step(sink: ([UInt8]) -> Bool) -> DrainResult {
    let sources = activeByBase.count + 1
    var source = nextSource
    var empty = 0
    while empty < sources {
      let result: DrainResult
      let userSource: Bool
      if source == -1 {
        result = kernel.step(sink: sink)
        userSource = false
      } else if source >= 0 && source < userCapacity {
        guard users.indices.contains(source), let box = users[source] else { return .invalid }
        result = box.step(allocator: &allocator, sink: sink)
        userSource = true
      } else if source < userCapacity + sampleCapacity {
        let sampleSlot = source - userCapacity
        guard source >= userCapacity, samples.indices.contains(sampleSlot),
          let box = samples[sampleSlot]
        else { return .invalid }
        result = box.step(sink: sink)
        userSource = false
      } else {
        let kernelUserSlot = source - userCapacity - sampleCapacity
        guard kernelUsers.indices.contains(kernelUserSlot),
          let box = kernelUsers[kernelUserSlot]
        else { return .invalid }
        result = box.step(allocator: &allocator, sink: sink)
        userSource = false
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
        guard userSource else {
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
